"""Lo que la persona decidió usar pese a un veto: una entrada por motor y versión.

Vive aparte de `motores-malos.json` a propósito: el veto se conserva con su causa y sigue frenando lo automático;
la decisión solo lo suspende para esa versión de ese motor. Un archivo ausente o ilegible equivale a no haber
decidido nada, así que nunca amplía lo permitido."""

from __future__ import annotations

import contextlib
import re
import time

from . import rutas, util

ARCHIVO = rutas.estado("motores-decisiones.json")


def clave(version) -> str:
    """«v1.2.0» y «1.2.0» son la misma versión; una identidad compuesta (`c-8db7003+t2.15`) se conserva entera."""
    return re.sub(r"^[vV](?=\d)", "", str(version or ""))


def _documento() -> dict:
    datos = util.leer_json(ARCHIVO, {})
    return datos if isinstance(datos, dict) else {}


def de(ident: str) -> dict[str, dict]:
    """Las decisiones vigentes de un motor, por versión."""
    fila = _documento().get(ident)
    return {v: d for v, d in fila.items() if isinstance(d, dict)} if isinstance(fila, dict) else {}


def vigente(ident: str, version) -> dict | None:
    return de(ident).get(clave(version)) if version else None


def anotar(ident: str, version, veto: dict) -> None:
    """Guarda la decisión con el veto que se aceptó. Quien llama tiene el candado común de vetos."""
    datos = _documento()
    fila = datos.get(ident) if isinstance(datos.get(ident), dict) else {}
    datos[ident] = {**fila, clave(version): {
        "causa": veto.get("causa"), "motivo": veto.get("motivo"), "cves": list(veto.get("cves") or []),
        "fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }}
    util.guardar_json(ARCHIVO, datos)


def cubre(aceptado: dict, veto: dict) -> bool:
    """¿Lo que aceptó la persona es lo que hay ahora? La misma causa y ningún aviso de seguridad que no viera."""
    return aceptado.get("causa") == veto["causa"] and set(veto["cves"]) <= set(aceptado.get("cves") or [])


@contextlib.contextmanager
def anotada(ident: str, version, veto: dict):
    """La decisión y lo que la hace efectiva van juntos: si lo de dentro falla, no queda anotada."""
    previa = vigente(ident, version)
    anotar(ident, version, veto)
    try:
        yield
    except BaseException:
        if previa is None:
            retirar(ident, version)
        raise


def avisar_version_segura(ident: str, nombre: str, version: str, segura: str) -> None:
    """Dice, sin tocar nada, que ya hay una versión sin veto que sustituye a la que la persona decidió usar."""
    import motores_prueba

    from . import avisos, idioma

    ficha = (util.leer_json(motores_prueba.ESTADO, {}) or {}).get(ident) or {}
    if ficha.get("version_segura") == segura:
        return   # ya se dijo: si la persona descartó el aviso, no reaparece en cada pasada
    motores_prueba.anotar_estado(ident, version_segura=segura)
    avisos.registrar_aviso_vigilante(
        f"motor-seguro:{ident}:{clave(segura)}",
        idioma.texto("motor_version_segura", nombre=nombre, version=version, segura=segura))


def avisar_seguridad_posterior(ident: str, nombre: str, version: str) -> None:
    """Dice una sola vez que la versión que la persona decidió usar tiene avisos de seguridad que no estaban cuando lo
    decidió. No la para: la ficha los enseña y la decisión sigue siendo suya."""
    import motores_prueba

    from . import avisos, idioma, motores

    decision, veto = vigente(ident, version), motores.veto_vigente(ident, version)
    if not decision or not veto:
        return
    actuales = veto["cves"] or ([veto["motivo"] or "cve"] if veto["causa"] == "cve" else [])
    previos = ((util.leer_json(motores_prueba.ESTADO, {}) or {}).get(ident) or {}).get("seguridad_avisada") or {}
    dichos = previos["avisos"] if previos.get("version") == clave(version) else []
    sabidos = {*(decision.get("cves") or []), *dichos}
    if decision.get("causa") == "cve":
        sabidos.add(decision.get("motivo") or "cve")
    nuevos = [c for c in actuales if c not in sabidos]
    if not nuevos:
        return
    motores_prueba.anotar_estado(ident, seguridad_avisada={"version": clave(version), "avisos": [*dichos, *nuevos]})
    avisos.registrar_aviso_vigilante(
        f"motor-cve:{ident}:{clave(version)}",
        idioma.texto("motor_aviso_posterior", nombre=nombre, version=version, avisos=", ".join(nuevos)))


def retirar(ident: str, version) -> bool:
    """Quita la decisión; `False` si no la había. Quien llama tiene el candado común de vetos."""
    datos = _documento()
    fila = datos.get(ident)
    if not isinstance(fila, dict) or fila.pop(clave(version), None) is None:
        return False
    if not fila:
        datos.pop(ident)
    util.guardar_json(ARCHIVO, datos)
    return True
