"""Órdenes de la puesta en marcha (`autoaprovision plan|confirmar|estado|seguir|continuar|parar`) que usa la app.

`plan` y `estado` solo leen. `confirmar` guarda el sí de la persona y arranca la instalación; `seguir` retoma lo que
se cortó o esperaba algo pasajero; `continuar` reintenta además lo que falló o la persona canceló; `parar` quita del plan
lo que no ha terminado y conserva lo que ya funciona.
"""

from __future__ import annotations

import contextlib
import json
import os
import sys
import time

from . import aprovision_consentimiento as consentimiento, aprovision_contrato as contrato
from . import aprovision_ejecutor as ejecutor, aprovision_journal as journal, aprovision_plan as plan
from . import autoaprovision_catalogo as catalogo, hardware, idioma, pesos_locales

VERSION_CONTRATO = 1
MAX_STDIN = 64 * 1024
ARRANQUE_S = 3.0
ORDENES = ("plan", "confirmar", "estado", "seguir", "continuar", "parar")


def _error(codigo: str, mensaje: str) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error", "error": {"codigo": codigo, "mensaje": mensaje}}


def _progreso(c: dict) -> int:
    """Bytes del modelo que ya están en el Mac, contando lo que se está descargando."""
    hechos = 0
    for pin in ejecutor.pines(c):
        presentes = sum(a["bytes"] for a in pin["archivos"]) - sum(a["bytes"] for a in pesos_locales.faltan(pin))
        fila = ejecutor.fila(pin) or {}
        en_curso = int(fila.get("bytes_hechos") or 0) if fila.get("estado") in ejecutor.ACTIVAS else 0
        hechos += min(sum(a["bytes"] for a in pin["archivos"]), max(presentes, en_curso))
    return hechos


def _a_medias(c: dict) -> int:
    """Lo que ocupa en el disco lo que `parar` borraría. Un archivo por tramos se crea con su tamaño final: cuentan los
    bloques que ha llenado."""
    ocupa = 0
    for ruta in ejecutor.restos(c):
        with contextlib.suppress(OSError):
            ocupa += os.stat(ruta).st_blocks * 512
    return ocupa


def _enteros(c: dict) -> int:
    """Lo que ocupan los archivos de un modelo sin terminar que sí bajaron enteros: `parar` no los borra."""
    return sum(a["bytes"] for p in catalogo.piezas(c) for a in p["archivos"] if os.path.isfile(pesos_locales.blob(p, a)))


def _faltan(pide: int) -> int | None:
    """Lo que hay que liberar para bajar `pide` bytes: 0 si ya hay sitio, y `None` si el disco no contesta."""
    sitio = plan._espacio(pide, 0)
    return None if sitio["motivo"] == "almacenamiento" else sitio["faltan_bytes"]


def _mas_capaz(ident: str, c: dict) -> dict | None:
    """Con el modelo ligero ya conversando, el que da mejores resultados en este Mac; `None` si no hay otro, ya se
    tiene, ya se está bajando o no cabe en el disco. Lleva la revisión del catálogo: es la que se comprueba después para saber si se tiene."""
    if ident not in ("chat", "vlm"):
        return None
    opciones = catalogo.elegir(hardware.perfil()["ram_gib"], [ident])[ident]["opciones"]
    if not opciones or opciones[1]["id"] != c["id"]:
        return None
    capaz = opciones[0]
    if _faltan(capaz["tamano_bytes"]) != 0:   # sin sitio, ofrecerlo solo estorba
        return None
    if plan.pesos_completos(capaz) or any(f["estado"] in ejecutor.ACTIVAS for f in ejecutor.filas_de(capaz["fuente"]["repo"])):
        return None
    return {"modelo": capaz["nombre"], **capaz["fuente"], "bytes": capaz["tamano_bytes"]}


def _capacidad(ident: str, m: dict, vigentes: dict) -> dict:
    c = catalogo.candidato(m["modalidades"][ident])
    ultimo = journal.ultimo(contrato.ruta_journal(), f"capacidad:{ident}") or {}
    datos = ultimo.get("datos") or {}
    situacion = (vigentes.get(f"capacidad:{ident}") or {}).get("estado") or "planificada"
    borrado = situacion == "lista" and ejecutor.sin_motor(c)
    if borrado:
        situacion = "fallo_reparable"
    lista = situacion == "lista"
    motor = plan.motor_real(c["motor"]) if c else None
    motivo = "motor_borrado" if borrado else None if lista or situacion == "planificada" else ejecutor.causa(ident, c)
    return {"id": ident, "candidato": m["modalidades"][ident], "modelo": c["nombre"] if c else None, "motor": motor,
            "estado": situacion, "motivo": motivo,
            "detalle": datos.get("detalle"),
            "memoria": {k: datos.get(k) for k in ("necesita_gib", "hay_gib")} if motivo == "memoria" else None,
            # Con lo que hay libre ahora, no cuando se detuvo: así se ve si ya se ha hecho sitio.
            "faltan_bytes": _faltan(int(datos.get("pide_bytes") or c["tamano_bytes"])) if motivo == "espacio" and c else None,
            "a_medias_bytes": 0 if lista or not c else _a_medias(c),
            "enteros_bytes": 0 if lista or not c else _enteros(c),
            "mas_capaz": _mas_capaz(ident, c) if lista and c else None,
            "en_pausa": ejecutor.en_pausa(c) if motivo == "pausada" else [], "total_bytes": c["tamano_bytes"] if c else 0,
            "hechos_bytes": 0 if not c else c["tamano_bytes"] if lista else _progreso(c),
            "resultado": m["salidas"].get(ident) if lista else None}


def estado() -> dict:
    m = consentimiento.leer()
    base = {"version_contrato": VERSION_CONTRATO, "error": None, "capacidades": []}
    if not m or not m["modalidades"]:
        return {**base, "estado": "sin_plan"}
    en_marcha = ejecutor.en_marcha()   # antes que el journal: si acaba entre ambas lecturas, se ve terminado
    vigentes = journal.estado_vigente(contrato.ruta_journal())
    filas = [_capacidad(k, m, vigentes) for k in catalogo.CAPACIDADES if k in m["modalidades"]]
    faltan = [f for f in filas if f["estado"] != "lista"]
    situacion = ("en_marcha" if en_marcha and faltan else "terminado" if not faltan else
                 "requiere_confirmacion" if all(f["estado"] == "requiere_confirmacion" for f in faltan) else "pendiente")
    return {**base, "estado": situacion, "capacidades": filas}


def _arrancar(repaso: float | None = None) -> dict:
    """Lanza la instalación y responde cuando ya está en marcha, para que la app no enseñe un paso atrás."""
    if not ejecutor.en_marcha():
        ejecutor.lanzar(repaso=repaso)
        limite = time.monotonic() + ARRANQUE_S
        while time.monotonic() < limite and not ejecutor.en_marcha():
            time.sleep(0.05)
    return estado()


def planificar(capacidades: list[str], rechazadas: list[str], ligeras: list[str] = ()) -> dict:
    try:
        return plan.planificar(capacidades, rechazadas, ligeras, aceptadas=consentimiento.aceptadas())
    except ValueError:
        return _error("entrada", idioma.texto("puesta_en_marcha_entrada"))


def confirmar(datos) -> dict:
    try:
        consentimiento.confirmar(datos)
    except consentimiento.Rechazo as e:
        return _error(e.codigo, idioma.texto(f"puesta_en_marcha_{e.codigo}"))
    return _arrancar()


def seguir() -> dict:
    return _arrancar(repaso=0) if ejecutor.hay_que_seguir(0) else estado()


def continuar() -> dict:
    return _arrancar() if ejecutor.hay_que_seguir() else estado()


def parar() -> dict:
    """Quita del plan lo que no ha terminado, corta lo que esté en marcha y borra lo que quedó a medias, también de una
    descarga que falló. Un archivo que ya bajó entero se queda, y lo que no trajo la puesta en marcha no se toca."""
    from . import descargas, instalar_motor, trabajos
    pendientes = ejecutor.pendientes()
    candidatos = [c for c in pendientes.values() if c]
    restos = [ruta for c in candidatos for ruta in ejecutor.restos(c)]   # antes de retirarlo: lo decide lo que se anotó al aceptar
    consentimiento.retirar(list(pendientes))
    for pin in (p for c in candidatos for p in ejecutor.pines(c)):
        if (fila := ejecutor.fila(pin)) and fila["estado"] in ejecutor.ACTIVAS and ejecutor.es_propia(fila):
            descargas.cancelar(fila["id"])
    for ruta in restos:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(ruta)
    motores = {plan.motor_real(c["motor"]) for c in candidatos}
    for t in trabajos.listar():
        if t.get("tipo") == "instalar_motor" and t.get("estado") == "en_curso" and trabajos.vivo(t) \
                and (t.get("meta") or {}).get("motor") in motores:
            instalar_motor.cancelar(t["id"])
    return estado()


def _listas(argv: list[str]) -> list[list[str]] | None:
    """`plan --json --capacidades a,b [--rechazadas x,y] [--ligeras a]`."""
    opciones = argv[2::2]
    if argv[1:3] != ["--json", "--capacidades"] or len(argv) % 2 \
            or opciones[1:] not in ([], ["--rechazadas"], ["--ligeras"], ["--rechazadas", "--ligeras"]):
        return None
    dadas = dict(zip(opciones, argv[3::2]))
    return [[x for x in dadas.get(o, "").split(",") if x] for o in ("--capacidades", "--rechazadas", "--ligeras")]


def despachar(argv: list[str], stdin=None) -> dict | None:
    """La respuesta de una orden de la puesta en marcha, o `None` si `argv` no es una de ellas."""
    if not argv or argv[0] not in ORDENES:
        return None
    try:
        if argv[0] == "plan" and (listas := _listas(argv)):
            return planificar(*listas)
        if argv == ["confirmar", "--json-stdin"]:
            texto = (stdin or sys.stdin).read(MAX_STDIN + 1)
            return confirmar(json.loads(texto) if len(texto) <= MAX_STDIN else None)
        if argv[1:] == ["--json"] and argv[0] in ("estado", "seguir", "continuar", "parar"):
            return {"estado": estado, "seguir": seguir, "continuar": continuar, "parar": parar}[argv[0]]()
        return _error("entrada", idioma.texto("puesta_en_marcha_entrada"))
    except json.JSONDecodeError:
        return _error("entrada", idioma.texto("puesta_en_marcha_entrada"))
    except contrato.ErrorContrato:
        return _error("registro", idioma.texto("puesta_en_marcha_registro"))
    except OSError:
        return _error("almacenamiento", idioma.texto("puesta_en_marcha_almacenamiento"))
