"""«Actualizar todos los motores», cuando lo pide la persona: pasa por todos los que hay puestos y cuenta qué ha sido de cada uno.

La pasada automática instala como mucho uno cada vez y lo deja al primer fallo, a propósito. Aquí la persona ha pedido todos: el
fallo de uno no corta los demás y ninguno se queda sin su línea en el resumen, que dice actualizado, al día, aplazado,
retenido o fallido, y por qué. Lo aplazado lo vuelve a intentar la pasada automática.

No abre nada que lo automático tenga cerrado por seguridad o por decisión de la persona (un aviso, un bloqueo, una versión
fijada): lo dice y se pide para ese motor, donde se ven los avisos antes de aceptarlos.
"""
from __future__ import annotations

import contextlib
import os
import time

from . import idioma, idioma_frases, mantenedores, motores, motores_prueba, procedencia, rutas, util

VERSION_CONTRATO = 1
RESUMEN = rutas.estado("motores-actualizacion.json")
AVISO = "motores-actualizar:resumen"
AVISO_S = 24 * 3600
ESPERA_CANDADO_S = 30
ESTADOS = ("completado", "aplazado", "retenido", "fallido", "al_dia")


def _fila(estado: str, de: str | None, motivo=None, a: str | None = None) -> dict:
    return {"estado": estado, "de": de, "a": a or de, "motivo": str(motivo)[:400] if motivo else None}


def _fijado(ident: str) -> bool:
    from . import actualizaciones_elemento as ae
    return ae._politica_de(ae._leer(), f"motor:{ident}", "motor")["canal"] == "fijado"


def _de_mantenedor(ident: str, orden: tuple[str, ...]) -> dict:
    antes = mantenedores.version_puesta(ident)
    publicada = mantenedores._anotado(ident).get("publicada")
    veto = motores.veto_vigente(ident, publicada)
    if veto and veto["causa"] in ("cve", "bloqueo") and ident not in motores.SIN_FRENOS:
        return _fila("retenido", antes, veto.get("motivo") or idioma.texto("motivo_bloqueado"))
    return mantenedores.poner_al_dia(ident, orden)


def _del_registro(ident: str, m: dict) -> dict:
    from . import actualizaciones_elemento as ae, cliente_github, motores_reconciliar
    antes = motores.version_instalada(ident)
    if motores.activa_autorizada(ident):
        return _fila("retenido", antes, idioma.texto("motores_todos_decidida"))
    nueva = motores.ultima_version(ident)
    version = nueva["version"]
    motores_prueba.anotar_estado(ident, instalada=antes, publicada=version, canal=nueva.get("canal"))
    if motores._sin_v(version) == motores._sin_v(antes) or motores.retrocede_de_previa(antes, version):
        return _fila("al_dia", antes)
    if nueva.get("canal") == "congelada":
        return _fila("retenido", antes, nueva.get("motivo"))
    fallo = motores_prueba.fallo_de(ident, version) or {}
    if fallo.get("causa") == motores.AvisosSinArreglo.codigo:   # daría lo mismo: los avisos son los que son
        return _fila("retenido", antes, fallo.get("motivo"))
    permitido, motivo = motores_reconciliar.autorizado_para_instalar(ident)
    if not permitido:
        return _fila("retenido", antes, motivo)
    with util.cerrojo(motores_reconciliar.ruta_candado(), no_bloqueante=True, plazo_s=ESPERA_CANDADO_S) as candado:
        if not candado.adquirido:
            return _fila("aplazado", antes, idioma.texto("motores_todos_otra"))
        puede, motivo = motores_reconciliar.guardas_instalacion(ident, tam=int(nueva.get("tam") or 0))
        if not puede:
            return _fila("aplazado", antes, motivo)
        try:
            hecho = ae._instalar_motor_auto(ident, nueva, motores_reconciliar._humo_de(ident))
        except motores.Aplazada as error:
            return _fila("aplazado", antes, error)
        except Exception as error:   # noqa: BLE001 — se cuenta y se sigue con el siguiente
            causa = error.__cause__ or error
            if cliente_github.es_pasajero(causa):
                return _fila("aplazado", antes, error)
            if not isinstance(causa, OSError):   # sin disco no se sabe nada de la versión
                motores_prueba.anotar_fallo(ident, version, error)
            return _fila("retenido" if isinstance(error, motores.AvisosSinArreglo) else "fallido", antes, error)
    motores_prueba.anotar_estado(ident, fallo=None)
    return _fila("completado", antes, a=hecho["version"])


def uno(ident: str, m: dict) -> dict | None:
    """Pone al día un motor. `None` si no está puesto o si no lo actualiza Brida."""
    from . import cliente_github, instalar_motor
    orden = instalar_motor.orden_de(ident)
    if m.get("desinstalado") or not (orden or m.get("gestion") == "registro") or not motores.instalado(ident):
        return None
    try:
        if suya := procedencia.motivo_de(ident):
            return _fila("retenido", None, suya)
        if _fijado(ident):
            return _fila("retenido", motores.version_instalada(ident), idioma.texto("motores_todos_fijado"))
        return _de_mantenedor(ident, orden) if orden else _del_registro(ident, m)
    except Exception as error:   # noqa: BLE001 — uno roto no deja a los demás sin actualizar
        estado = "aplazado" if cliente_github.es_pasajero(error) else "fallido"
        return _fila(estado, None, str(error) or type(error).__name__)


def frase(filas: list[dict]) -> str:
    """El resumen, una línea por motor; los que ya estaban al día van juntos."""
    lineas = []
    for estado in ESTADOS[:-1]:
        for f in filas:
            if f["estado"] == estado:
                motivo = idioma_frases.para_la_persona(f["motivo"] or "").rstrip(". ")
                lineas.append(_dicho(f"motores_todos_{estado}", nombre=f["nombre"], de=f["de"] or "—", a=f["a"] or "—",
                                     motivo=motivo or "—"))
    if al_dia := [f["nombre"] for f in filas if f["estado"] == "al_dia"]:
        lineas.append(_dicho("motores_todos_al_dia", nombres=", ".join(al_dia)))
    return "\n".join(lineas) or _dicho("motores_todos_ninguno")


def _dicho(clave: str, **valores: str) -> str:
    return idioma.texto(clave, codigo=idioma.de_la_persona(), **valores)


def leer() -> dict:
    datos = util.leer_json(RESUMEN, {})
    return datos if isinstance(datos, dict) else {}


def pasada(marca: str, registro=None) -> list[dict]:
    """Todos, uno detrás de otro. `marca` es el archivo que dice que está en marcha. `registro` es un texto abierto donde
    queda una línea por motor."""
    from . import avisos
    filas: list[dict] = []
    datos = {"version_contrato": VERSION_CONTRATO, "inicio": time.time(), "fin": None, "motores": filas}
    try:
        util.guardar_json(RESUMEN, datos)
        for aviso in motores.adoptar_legados():
            _apuntar(registro, aviso)
        motores.limpiar_cache_canal()
        for ident, m in motores.registro().items():
            with open(marca, "w", encoding="utf-8"):   # sigue en marcha: su hora es la del último motor
                pass
            if (fila := uno(ident, m)) is None:
                continue
            filas.append({"id": ident, "nombre": m.get("nombre") or ident, **fila})
            _apuntar(registro, f"{ident}: {fila['estado']} · {fila['de']} → {fila['a']} · {fila['motivo'] or ''}")
            util.guardar_json(RESUMEN, datos)
    finally:
        util.guardar_json(RESUMEN, {**datos, "fin": time.time()})
        with contextlib.suppress(OSError):
            os.unlink(marca)
    avisos.registrar_aviso_vigilante(AVISO, frase(filas), caduca=time.time() + AVISO_S)
    return filas


def _apuntar(registro, texto: str) -> None:
    if registro is not None:
        print(f"[{time.strftime('%F %T')}] {texto}", file=registro, flush=True)
