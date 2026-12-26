"""Pone en el Mac lo que la persona aceptó: motores, modelos y una primera prueba de cada capacidad.

Corre en su propio proceso y sobrevive a la app. No guarda por dónde iba: en cada pasada compara lo aceptado con lo que ya
hay y sigue por lo que falta, así que reanudar tras cerrar la app, un corte o un reinicio es volver a lanzarlo. El
journal cuenta qué pasó con cada pieza y es lo que lee la app.
"""

from __future__ import annotations

import datetime as dt
import os
import subprocess
import sys
import time

from . import aprovision_consentimiento as consentimiento, aprovision_contrato as contrato
from . import aprovision_journal as journal, aprovision_plan as plan, aprovision_pesos
from . import autoaprovision_catalogo as catalogo, hardware, pesos_locales, rangos, rutas, util

VERSION_CONTRATO = 1
SONDEO_S, ESPERA_TURNO_S = 1.0, 5.0
INTENTOS_COLA = 60   # veces que se relanza a quien atiende la cola sin que llegue a coger la descarga
ESPERAS_S = (5, 30, 120)
REPASO_S = 900
PASAJEROS = ("red", "descarga", "aplazada")
CODIGOS_VETO = {"bloqueo", "vetada", "vetos"}
CODIGOS_PASAJEROS = {"red_temporal", "aplazada", "instalacion"}
ACTIVAS = ("en cola", "preparando", "descargando", "verificando", "probando", "pausada")


class Detenida(RuntimeError):
    """Una capacidad que no puede seguir ahora: `estado` es el del journal, `codigo`, la causa que enseña la app, y
    `datos`, las cifras de esa causa."""

    def __init__(self, estado: str, codigo: str, detalle: str = "", datos: dict | None = None):
        super().__init__(detalle or codigo)
        self.estado, self.codigo, self.datos = estado, codigo, datos or {}


class Cancelada(Exception):
    """La persona quitó la capacidad del plan mientras se instalaba."""


# ── Registro ────────────────────────────────────────────────────────────────────────────────────────────────────
def _anotar(elemento: str, estado: str, codigo: str | None = None, **datos) -> None:
    actual = (journal.estado_vigente(contrato.ruta_journal()).get(elemento) or {}).get("estado")
    if estado == "lista" and actual not in (None, "desconocido", "planificada", "promoviendo", "ocupada", "lista"):
        journal.registrar_cambio(contrato.ruta_journal(), elemento, "promoviendo")
    journal.registrar_cambio(contrato.ruta_journal(), elemento, estado, motivo=codigo, datos=datos)


def pendientes() -> dict[str, dict]:
    """`{capacidad: candidato}` de lo aceptado que aún no ha llegado al final, en el orden en que se instala."""
    m = consentimiento.leer()
    if not m:
        return {}
    estados = journal.estado_vigente(contrato.ruta_journal())
    candidatos = {k: catalogo.candidato(m["modalidades"][k]) for k in catalogo.CAPACIDADES if k in m["modalidades"]}
    return {k: c for k, c in candidatos.items()
            if (estados.get(f"capacidad:{k}") or {}).get("estado") != "lista" or sin_motor(c)}


def sin_motor(c: dict | None) -> bool:
    """¿Llegó al final, pero alguien ha borrado después su motor? Con su disco fuera no se sabe, y si lo desinstaló la
    persona no falta nada."""
    from . import averias_motor
    return c is not None and averias_motor.borrado(plan.motor_real(c["motor"]))


def _exigir_vigente(capacidad: str, ident: str) -> None:
    """Entre dos pasos: ¿la persona lo sigue queriendo, y es lo mismo que aceptó?"""
    m = consentimiento.leer()
    if not m or m["modalidades"].get(capacidad) != ident:
        raise Cancelada(capacidad)
    if consentimiento.pendiente_de_confirmar(m, ident):
        raise Detenida("requiere_confirmacion", "cambio")


def _con_reintentos(accion, esperar):
    """Repite lo que falló por algo pasajero, cada vez con más espera; lo demás sale a la primera."""
    maximo = (consentimiento.leer() or {}).get("politica", {}).get("max_reintentos", len(ESPERAS_S))
    for intento in range(maximo + 1):
        try:
            return accion()
        except Detenida as e:
            if e.codigo not in PASAJEROS or intento == maximo:
                raise
            esperar(ESPERAS_S[min(intento, len(ESPERAS_S) - 1)])
    raise AssertionError("sin intentos")


# ── Motor ───────────────────────────────────────────────────────────────────────────────────────────────────────
def _elegido_tras_desinstalar(ident: str) -> bool:
    """¿Confirmó la persona un plan con este motor después de desinstalarlo? Un sí anterior ya no vale."""
    from . import motores_desinstalados
    fila, m = motores_desinstalados.de(ident), consentimiento.leer()
    if not fila or not m or ident not in (m.get("motores") or {}).get("permitidos", []):
        return False
    return _instante(m.get("generado")) > _instante(fila.get("fecha"))


def _instante(texto) -> float:
    try:
        return dt.datetime.fromisoformat(str(texto).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def _instalar_motor(ident: str) -> None:
    from . import instalar_motor, motores
    pedido = _elegido_tras_desinstalar(ident)
    if (motores.registro().get(ident) or {}).get("desinstalado") and not pedido:
        raise Detenida("requiere_confirmacion", "motor_desinstalado", str(motores.Desinstalado(ident)))
    propuesta = instalar_motor.propuesta(ident, explicita=True) if pedido else instalar_motor.propuesta(ident)
    if propuesta.get("veto"):   # la persona eligió el motor, no una versión con avisos
        raise Detenida("requiere_confirmacion", "vetado", str(propuesta.get("aviso") or ""))
    error = propuesta.get("error")
    if not error:
        huella = instalar_motor.huella(propuesta)
        propuesta["confirmacion"] = {**propuesta["confirmacion"], "confirmado": True, "huella": huella}
        # La persona ya confirmó este motor en el plan; un aviso de seguridad posterior no lo cubre aquel sí.
        resultado = instalar_motor.iniciar(propuesta, pedido=pedido, _firma_verificada=True)
        if resultado["estado"] == "completado":
            return
        error = resultado.get("error") or {"codigo": resultado["estado"], "mensaje": ""}
    codigo, detalle = error["codigo"], error["mensaje"]
    if codigo in CODIGOS_VETO:
        raise Detenida("requiere_confirmacion", "vetado", detalle)
    if codigo == "cancelado":
        raise Detenida("fallo_reparable", "cancelada", detalle)
    if codigo in CODIGOS_PASAJEROS:
        raise Detenida("esperando_red" if codigo == "red_temporal" else "fallo_reparable",
                       "aplazada" if codigo == "aplazada" else "red", detalle)
    raise Detenida("fallo_reparable", "motor", detalle)


def _asegurar_motor(capacidad: str, c: dict, dormir) -> None:
    if plan.motor_instalado(c["motor"]):
        return
    ident = plan.motor_real(c["motor"])
    _anotar(f"capacidad:{capacidad}", "instalando", motor=ident)
    _anotar(f"motor:{ident}", "instalando")
    try:
        _con_reintentos(lambda: _instalar_motor(ident), dormir)
    except Detenida as e:
        _anotar(f"motor:{ident}", e.estado, e.codigo, detalle=str(e)[:300])
        raise
    _anotar(f"motor:{ident}", "lista")


# ── Pesos ───────────────────────────────────────────────────────────────────────────────────────────────────────
def pines(c: dict) -> list[dict]:
    """Las entradas de la cola de descargas que traen un candidato: una por componente en ComfyUI, una por repo en el
    resto."""
    salida = []
    for pieza in catalogo.piezas(c):
        base = {"fuente": pieza["fuente"], "licencia": pieza["licencia"]}
        if c["motor"] == "comfyui":
            salida += [{**base, "archivos": [a], "carpeta_comfyui": plan.carpeta_comfyui(a["ruta"])} for a in pieza["archivos"]]
        else:
            salida.append({**base, "archivos": pieza["archivos"]})
    return salida


def _entrada_lista_cerrada(pin: dict) -> dict | None:
    """Un repo que su motor tiene en una lista cerrada se pide por ella: conserva todas sus comprobaciones."""
    from . import motores
    repo = pin["fuente"]["repo"]
    motor = next((ident for ident, entrada in motores.registro().items()
                  if any(b.get("repo") == repo for b in entrada.get("pesos") or [])), None)
    return {"origen": "hf", "repo": repo, "para_motor": motor} if motor else None


def _es_de(fila: dict, pin: dict) -> bool:
    entrada = fila.get("entrada") or {}
    if entrada.get("pin"):
        return entrada["pin"] == pin
    return bool(entrada.get("para_motor")) and entrada.get("repo") == pin["fuente"]["repo"]


def fila(pin: dict) -> dict | None:
    """La última fila de la cola que trae este pin."""
    from . import descargas
    return next((f for f in reversed(descargas.cola()) if _es_de(f, pin)), None)


def filas_de(repo: str) -> list[dict]:
    """Las filas de la cola que traen algo de ese repositorio, las haya pedido quien las haya pedido."""
    from . import descargas
    return [f for f in descargas.cola() if repo.casefold() in
            {str(d.get("repo")).casefold() for d in (f.get("entrada") or {}, f.get("plan") or {})}]


def es_propia(fila: dict) -> bool:
    """¿La puso en la cola la puesta en marcha? Lo que la persona pidió por su cuenta no se cancela ni se borra con ella."""
    return bool((fila.get("entrada") or {}).get("pin")) or bool((fila.get("resumen") or {}).get("puesta_en_marcha"))


def restos(c: dict) -> list[str]:
    """Dónde quedaría lo que la puesta en marcha deja a medias de un modelo: es lo que se borra al descartarlo. Quedan
    fuera lo que ya estaba a medias cuando la persona lo aceptó y los repositorios de los que ella ha pedido otra descarga."""
    m = consentimiento.leer()
    previos = consentimiento.previos(m, c["id"]) if m else None
    salida = []
    for pin in pines(c):
        if any(not es_propia(f) and f["estado"] != "hecho" for f in filas_de(pin["fuente"]["repo"])):
            continue
        if previos is None and not ((f := fila(pin)) and es_propia(f)):   # aceptado antes de que se anotara: solo con prueba
            continue
        for blob in (pesos_locales.blob(pin, a) for a in pin["archivos"] if pesos_locales._huella(a) not in (previos or ())):
            salida += [rangos.parcial(blob), rangos.estado(blob)]
    return salida


def _encolar(pin: dict) -> str:
    """Id de la fila que trae el pin: la que ya está en marcha, la que falló (se reintenta con sus tramos) o una nueva."""
    from . import descargas, hf
    previa = fila(pin)
    if previa and previa["estado"] in ACTIVAS:
        descargas.lanzar_trabajador()
        return previa["id"]
    if previa and previa["estado"] == "fallo" and es_propia(previa) \
            and previa.get("estado_pin") not in aprovision_pesos.DISCREPANCIAS:
        descargas.reintentar(previa["id"])
        return previa["id"]
    cerrada = _entrada_lista_cerrada(pin)
    if cerrada:
        ident = descargas.encolar(cerrada, {"que": cerrada["repo"], "bytes": sum(a["bytes"] for a in pin["archivos"]),
                                             "puesta_en_marcha": True})["id"]
    else:
        try:
            r = aprovision_pesos.encolar(pin, aceptado=True)
        except hf.ErrorRed as e:
            raise Detenida("esperando_red", "red", str(e)) from None
        except (hf.ErrorRemoto, ValueError) as e:
            raise Detenida("fallo_reparable", "descarga", str(e)) from None
        if r["estado"] != "en_cola":
            raise Detenida("licencia_bloqueada" if r["estado"] == "requiere_aceptacion" else
                           "esperando_volumen" if r["estado"] == "bloqueado" else "checksum_fallido",
                           {"requiere_aceptacion": "licencia", "bloqueado": "almacenamiento"}.get(r["estado"], "integridad"),
                           r["motivo"])
        ident = r["trabajo"]
    descargas.lanzar_trabajador()
    return ident


def _esperar_fila(ident: str, capacidad: str, candidato: str, dormir) -> None:
    from . import acceso_almacenamiento, descargas
    intentos = 0
    while True:
        fila = next((f for f in descargas.cola() if f["id"] == ident), None)
        estado = (fila or {}).get("estado")
        if estado == "hecho":
            return
        if estado == "pausada":
            if fila.get("motivo_pausa") == "espacio":
                raise Detenida("esperando_espacio", "espacio", fila["mensaje"])
            raise Detenida("esperando_usuario", "pausada", fila["mensaje"])
        if estado == "pendiente":
            from .aprovision_prueba import falta_memoria
            if falta := falta_memoria(fila.get("memoria_gib")):
                raise Detenida("esperando_usuario", "memoria", fila["mensaje"], falta)
            raise Detenida("fallo_reparable", "aplazada", fila["mensaje"])
        if estado == "fallo" and fila.get("causa") == "no_cabe":
            raise Detenida("incompatible", "no_cabe", fila["mensaje"], {"reposo_gib": hardware.perfil().get("wired_reposo_gib")})
        if estado == "fallo":
            if fila.get("estado_pin") in aprovision_pesos.DISCREPANCIAS:
                raise Detenida("checksum_fallido", "integridad", fila["mensaje"])
            raise Detenida("fallo_reparable", "descarga", fila["mensaje"])
        if estado in (None, "cancelado"):
            raise Detenida("fallo_reparable", "cancelada")
        if estado == "probando":
            _anotar(f"capacidad:{capacidad}", "configurando")
        if descargas.revisar():   # nadie la atiende: su trabajador se cerró a medias o no llega a arrancar
            intentos += 1
            if intentos == INTENTOS_COLA:
                raise Detenida("fallo_reparable", "inesperado", "nadie atiende la cola de descargas")
            if intentos == 5:
                acceso_almacenamiento.comprobar_apertura()
            descargas.lanzar_trabajador()
        _exigir_vigente(capacidad, candidato)
        dormir(SONDEO_S)


def _hay_sitio(c: dict, encontrados: dict[str, str]) -> None:
    """Comprueba el espacio antes de bajar o copiar nada. `encontrados`: los archivos que ya están en otra parte."""
    pide = plan._modelo(c, encontrados)["falta_bytes"] + plan.bytes_de_otro_volumen(encontrados)
    sitio = plan._espacio(pide, 0)
    if not sitio["cabe"]:
        raise Detenida("esperando_volumen" if sitio["motivo"] == "almacenamiento" else "esperando_espacio", sitio["motivo"],
                       datos={"pide_bytes": pide})


def _traer(pin: dict, capacidad: str, c: dict, dormir) -> None:
    try:
        _esperar_fila(_encolar(pin), capacidad, c["id"], dormir)
    except Detenida as e:
        if e.codigo == "descarga":   # si el disco se ha llenado mientras bajaba, repetirla no lo arregla: se dice cuánto falta
            _hay_sitio(c, {})
        raise


def _enlazar_comfyui(c: dict) -> None:
    """Un componente que ya estaba entero en la caché no pasa por la cola: falta enlazarlo donde lo busca ComfyUI."""
    from . import imagen
    for pieza in catalogo.piezas(c):
        for a in pieza["archivos"]:
            enlace = imagen.enlazar_para_comfyui(pesos_locales.en_cache(pieza, a), plan.carpeta_comfyui(a["ruta"]))
            if not os.path.exists(enlace + ".hf.json"):
                util.guardar_json(enlace + ".hf.json", {
                    "origen": "huggingface", "repo": pieza["fuente"]["repo"], "revision": pieza["fuente"]["revision"],
                    "archivo": a["ruta"], "licencia": pieza["licencia"]["identificador"]}, 0o644)


def _asegurar_pesos(capacidad: str, c: dict, dormir) -> None:
    if plan.modelo_listo(c):
        return
    _anotar(f"capacidad:{capacidad}", "descargando")
    _anotar(f"modelo:{c['id']}", "descargando")
    try:
        encontrados = pesos_locales.buscar(plan.archivos_que_faltan(c))
        _hay_sitio(c, encontrados)
        for pieza in catalogo.piezas(c):
            pesos_locales.adoptar(pieza, encontrados)
        _hay_sitio(c, {})   # lo que se parecía sin serlo hay que bajarlo
        for pin in pines(c):
            falta = bool(pesos_locales.faltan(pin))
            if falta or "chat" in c["modalidades"]:   # el alta de un modelo de chat también la hace la cola
                _con_reintentos(lambda pin=pin: _traer(pin, capacidad, c, dormir), dormir)
        if c["motor"] == "comfyui":
            _enlazar_comfyui(c)
    except Detenida as e:
        _anotar(f"modelo:{c['id']}", e.estado, e.codigo, detalle=str(e)[:300], **e.datos)
        raise
    _anotar(f"modelo:{c['id']}", "lista")


def _probar(probar, capacidad: str, c: dict) -> dict | None:
    from .aprovision_prueba import NoSupera
    try:
        return probar(capacidad, c, lambda: _exigir_vigente(capacidad, c["id"]))
    except NoSupera as e:
        raise Detenida("esperando_usuario" if e.codigo == "memoria" else "fallo_reparable", e.codigo, str(e), e.datos) from None


# ── Pasada ──────────────────────────────────────────────────────────────────────────────────────────────────────
def _instalar(capacidad: str, c: dict | None, probar, dormir) -> None:
    if c is None:   # el catálogo ya no trae el modelo que aceptó: hay que enseñarle el nuevo
        raise Detenida("requiere_confirmacion", "cambio")
    _exigir_vigente(capacidad, c["id"])
    _asegurar_motor(capacidad, c, dormir)
    _exigir_vigente(capacidad, c["id"])
    _asegurar_pesos(capacidad, c, dormir)
    _exigir_vigente(capacidad, c["id"])
    _anotar(f"capacidad:{capacidad}", "smoke")
    salida = _con_reintentos(lambda: _probar(probar, capacidad, c), dormir)
    if salida:
        consentimiento.anotar_salida(capacidad, {"candidato": c["id"], **salida})
    _anotar(f"capacidad:{capacidad}", "lista")


def _estado(capacidad: str) -> str | None:
    return (journal.estado_vigente(contrato.ruta_journal()).get(f"capacidad:{capacidad}") or {}).get("estado")


def _anotar_fallo(capacidad: str, estado: str, codigo: str, detalle: str, datos: dict | None = None) -> None:
    if _estado(capacidad) != "retirada_por_el_usuario":   # lo canceló mientras fallaba
        _anotar(f"capacidad:{capacidad}", estado, codigo, detalle=detalle[:300], **(datos or {}))


def _toca(capacidad: str, c: dict | None, intentadas: set[str], repaso: float | None) -> bool:
    """¿Se instala en esta pasada? Lo que no cabe en este Mac espera a que la persona lo vuelva a pedir. Un repaso solo
    vuelve a lo que esperaba algo pasajero: no repite lo que falló por otra causa ni lo que la persona canceló."""
    if capacidad in intentadas:
        return _estado(capacidad) == "planificada" or _reanudada(capacidad, c)
    return not _no_cabe(capacidad) and (repaso is None or _toca_ya(capacidad, repaso))


def ejecutar(*, probar=None, dormir=time.sleep, repaso: float | None = None) -> str:
    """Instala lo que falte de lo aceptado. Devuelve `terminado`, `pendiente` u `ocupado` si ya hay otra pasada. Lo que
    falla no detiene lo demás; lo que se añada mientras corre también se instala. `repaso`: solo lo pasajero que lleve
    esos segundos esperando."""
    from . import aprovision_prueba
    probar = probar or aprovision_prueba.probar
    # Con unos segundos de espera, un sí que llega justo cuando otra pasada termina no se queda sin atender.
    with util.cerrojo(_ruta_cerrojo(), plazo_s=ESPERA_TURNO_S) as turno:
        if not turno.adquirido:
            return "ocupado"
        intentadas: set[str] = set()
        while True:
            faltan = pendientes()
            capacidad = next((k for k, c in faltan.items() if _toca(k, c, intentadas, repaso)), None)
            if capacidad is None:
                return "pendiente" if faltan else "terminado"
            c = faltan[capacidad]
            intentadas.add(capacidad)
            try:
                _instalar(capacidad, c, probar, dormir)
            except Cancelada:
                continue
            except Detenida as e:
                _anotar_fallo(capacidad, e.estado, e.codigo, str(e), e.datos)
            except Exception as e:   # noqa: BLE001 — una capacidad rota no deja sin instalar las demás
                _anotar_fallo(capacidad, "fallo_reparable", "inesperado", f"{type(e).__name__}: {e}")


def _ruta_cerrojo() -> str:
    return rutas.estado("aprovision/ejecutor.lock")


def en_marcha() -> bool:
    if not os.path.exists(_ruta_cerrojo()):
        return False
    with util.cerrojo(_ruta_cerrojo(), no_bloqueante=True, plazo_s=0.05) as turno:
        return not turno.adquirido


def lanzar(*, repaso: float | None = None) -> None:
    """Un proceso propio, en su sesión: cerrar la app no lo corta."""
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) and not rutas.aislado() else []
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.aprovision_ejecutor"),
                      *([] if repaso is None else ["--repaso", str(repaso)])], cwd=rutas.cwd_seguro(),
                     env={**os.environ, "PATH": rutas.PATH_COMPLETO,
                          "PYTHONPATH": os.path.dirname(os.path.dirname(os.path.abspath(__file__)))},
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def _sin_volver_a_preguntar() -> list[str]:
    """Las capacidades por terminar que siguen siendo exactamente lo que la persona aceptó y caben en este Mac."""
    m = consentimiento.leer()
    return [k for k, c in pendientes().items() if c and not consentimiento.pendiente_de_confirmar(m, c["id"])
            and not _no_cabe(k)]


def hay_que_seguir(repaso: float | None = None) -> bool:
    """¿Queda algo que instalar? Con `repaso`, solo cuenta lo que se retoma sin que la persona lo pida."""
    return any(repaso is None or _toca_ya(k, repaso) for k in _sin_volver_a_preguntar())


def _no_cabe(capacidad: str) -> bool:
    """El alta la rechazó por memoria y nada ha cambiado. El alta cuenta con la memoria en reposo del Mac, y esa medida
    baja cuando se toma con menos cosas abiertas: entonces se vuelve a probar."""
    if _estado(capacidad) != "incompatible":
        return False
    ultimo = journal.ultimo(contrato.ruta_journal(), f"capacidad:{capacidad}") or {}
    entonces, ahora = (ultimo.get("datos") or {}).get("reposo_gib"), hardware.perfil().get("wired_reposo_gib")
    return entonces is None or ahora is None or ahora >= entonces


def en_pausa(c: dict | None) -> list[str]:
    """Las descargas de un candidato que la persona ha dejado en pausa."""
    return [f["id"] for pin in (pines(c) if c else []) if (f := fila(pin)) and f["estado"] == "pausada"]


def causa(capacidad: str, c: dict | None) -> str | None:
    """Por qué se detuvo una capacidad. Una descarga en pausa que después se cancela cuenta como cancelada."""
    motivo = (journal.ultimo(contrato.ruta_journal(), f"capacidad:{capacidad}") or {}).get("motivo")
    if motivo == "pausada" and any((fila(pin) or {}).get("estado") == "cancelado" for pin in (pines(c) if c else [])):
        return "cancelada"
    return motivo


def _reanudada(capacidad: str, c: dict | None) -> bool:
    """¿Se detuvo porque su descarga estaba en pausa y la persona la ha reanudado?"""
    return causa(capacidad, c) == "pausada" and not en_pausa(c)


def _toca_ya(capacidad: str, espera_s: float) -> bool:
    """Lo cortado a medias y lo que la persona reanuda siguen enseguida; lo que esperaba a la red, al disco, a la memoria
    o a que el Mac estuviera libre, cuando lleva `espera_s`. Un fallo de otro tipo espera a la persona."""
    ultimo = journal.ultimo(contrato.ruta_journal(), f"capacidad:{capacidad}")
    if ultimo is None or ultimo["a"] in ("planificada", "descargando", "instalando", "configurando", "smoke", "promoviendo"):
        return True
    if ultimo.get("motivo") == "pausada":
        return _reanudada(capacidad, pendientes().get(capacidad))
    if ultimo["a"] == "incompatible":
        return not _no_cabe(capacidad)
    if ultimo["a"] not in contrato.ESTADOS_ESPERA and ultimo.get("motivo") not in PASAJEROS:
        return False
    return not util.reciente(dt.datetime.fromisoformat(ultimo["fecha"]).timestamp(), espera_s)


def revisar() -> bool:
    """Lo llama el vigilante: sigue donde se quedó tras un corte o un reinicio, si nadie está en ello. Con el registro
    dañado no hay nada que seguir: se repara cuando la persona vuelve a elegir."""
    try:
        toca = hay_que_seguir(REPASO_S)
    except contrato.ErrorContrato:
        return False
    if not toca or en_marcha():
        return False
    lanzar(repaso=REPASO_S)
    return True


if __name__ == "__main__":
    pedido = float(sys.argv[2]) if sys.argv[1:2] == ["--repaso"] else None
    sys.exit(0 if ejecutar(repaso=pedido) in ("terminado", "ocupado") else 1)
