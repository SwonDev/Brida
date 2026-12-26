"""El sí de la persona a un plan de puesta en marcha, guardado en el manifiesto de aprovisionamiento.

Se verifica una vez y se sella: reanudar no vuelve a preguntar, y nada que cambie después —otro modelo en el catálogo,
otra licencia, el archivo tocado a mano— se instala con aquel sí. Aquí no se descarga nada.
"""

from __future__ import annotations

import datetime as _dt
import os

from . import aprovision_contrato as contrato, aprovision_journal as journal, aprovision_plan as plan
from . import autoaprovision_catalogo as catalogo, firmas, pesos_locales, rangos, util

VERSION_CONTRATO = 1
ACCION = "aprovision.confirmar"
CAMPOS = {"version_contrato", "capacidades", "rechazadas", "ligeras", "licencias", "confirmacion"}
SELLADO = ("motores", "licencias", "modalidades", "pines")


class Rechazo(ValueError):
    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo


def _cerrojo():
    return util.cerrojo(contrato.ruta_manifiesto() + ".lock")


def _sellado(manifiesto: dict) -> dict:
    return {"accion": ACCION, **{k: manifiesto[k] for k in SELLADO}}


def leer() -> dict | None:
    """El manifiesto, o `None` si la persona aún no ha elegido nada. Uno ilegible lanza `ErrorContrato`."""
    try:
        return contrato.cargar(contrato.ruta_manifiesto())
    except contrato.ErrorContrato as e:
        if e.codigo == "ausente":
            return None
        raise


def _legible() -> dict | None:
    """El manifiesto, o `None` si no lo hay o está dañado. Un disco que no responde sigue siendo un error."""
    try:
        return leer()
    except contrato.ErrorContrato as e:
        if e.codigo == "io":
            raise
        return None


def aceptadas() -> dict[str, str]:
    """`{licencia: sha256 del texto aceptado}`; vacío si el sello no vale o el manifiesto no se puede leer."""
    m = _legible()
    return {x["id"]: x["sha256"] for x in m["licencias"]} if m and vigente(m) else {}


def vigente(manifiesto: dict) -> bool:
    return firmas.sello_valido(_sellado(manifiesto), manifiesto["perfil"].get("sello"))


def previos(manifiesto: dict, ident: str) -> list[str] | None:
    """Las huellas de los archivos de ese modelo que ya estaban a medio bajar cuando la persona lo aceptó: no son de la
    puesta en marcha. `None` si no consta."""
    return (manifiesto["perfil"].get("previos") or {}).get(ident)


def _a_medias(candidato: dict) -> list[str]:
    return [pesos_locales._huella(a) for p in catalogo.piezas(candidato) for a in p["archivos"]
            if os.path.isfile(rangos.parcial(pesos_locales.blob(p, a)))]


def pendiente_de_confirmar(manifiesto: dict, ident: str) -> bool:
    """¿El candidato ya no es exactamente el que la persona aceptó?"""
    c = catalogo.candidato(ident)
    return c is None or manifiesto["pines"].get(ident) != catalogo.huella([c]) or not vigente(manifiesto)


def _validar(datos) -> tuple[list, list, list, list, dict]:
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO or set(datos) - CAMPOS:
        raise Rechazo("entrada", "campos: version_contrato, capacidades, rechazadas?, ligeras?, licencias?, confirmacion")
    listas = [datos.get(k, []) for k in ("capacidades", "rechazadas", "ligeras", "licencias")]
    if any(not isinstance(v, list) or any(not isinstance(x, str) for x in v) for v in listas):
        raise Rechazo("entrada", "capacidades, rechazadas, ligeras y licencias son listas de textos")
    conf = datos.get("confirmacion")
    return *listas, conf if isinstance(conf, dict) else {}


def confirmar(datos) -> dict:
    """Comprueba el sí contra el plan de ahora mismo y lo guarda. Devuelve el manifiesto; `Rechazo` si algo no casa."""
    capacidades, rechazadas, ligeras, licencias, conf = _validar(datos)
    try:
        p = plan.planificar(capacidades, rechazadas, ligeras, aceptadas=aceptadas())
    except ValueError as e:
        raise Rechazo("entrada", str(e)) from None
    if conf.get("confirmado") is not True or conf.get("huella") != p["huella"]:
        raise Rechazo("confirmacion", "la confirmación no corresponde al plan actual")
    exigidas = {x["id"] for x in p["licencias"] if not x["aceptada"]}
    if not exigidas <= set(licencias) or exigidas & set(rechazadas):
        raise Rechazo("licencia", "faltan licencias por aceptar: " + ", ".join(sorted(exigidas - set(licencias))))
    if not p["cabe"]:
        raise Rechazo(p["motivo"], "no hay sitio para lo elegido")
    with firmas.verificacion(conf, accion=ACCION, huella=p["huella"]) as v:
        if error := v.error or v.revalidar():
            raise Rechazo("firma", error["mensaje"])
        _apartar_lo_danado()
        if p["biblioteca_por_crear"]:
            _crear_biblioteca(p["biblioteca_por_crear"])
        return _guardar(p, exigidas)


def _apartar_lo_danado() -> None:
    """Un manifiesto o un diario ilegibles se guardan aparte y el sí nuevo empieza de cero: no hereda nada que no se pueda
    leer. Lo que ya funcionaba se comprueba otra vez al instalar."""
    ruta = contrato.ruta_manifiesto()
    with _cerrojo():
        if _legible() is None and os.path.lexists(ruta):
            os.replace(ruta, journal.nombre_apartado(ruta))
    try:
        journal.estado_vigente(contrato.ruta_journal())
    except contrato.ErrorContrato as e:
        if e.codigo != "journal_corrupto":
            raise
        journal.cuarentena(contrato.ruta_journal())


def _crear_biblioteca(ruta: str) -> None:
    """Elige y crea la carpeta que la persona ha visto en el plan, por el mismo camino que al elegirla a mano."""
    from . import primera_ejecucion
    raices = primera_ejecucion.detectar({"comprobaciones": ["raices"], "biblioteca": ruta})["raices"]["propuesta"]
    r = primera_ejecucion.guardar({"confirmado": True, "raices": {x["clave"]: x["ruta"] for x in raices}})
    if r["error"]:
        raise Rechazo("almacenamiento", r["error"]["mensaje"])


def _guardar(p: dict, aceptadas_ahora: set[str]) -> dict:
    ahora = _dt.datetime.now(_dt.timezone.utc).isoformat()
    with _cerrojo():
        previo = leer()
        previo = previo if previo and vigente(previo) else None
        m = previo or contrato.validar_manifiesto({"politica": {"actualizacion": "preguntar"}})
        ids = sorted({*m["motores"]["permitidos"], *(x["id"] for x in p["motores"])})
        elegidas = {c["id"]: c["candidato"] for c in p["capacidades"] if c["candidato"]}
        # Lo que ya estaba aceptado conserva su nota: lo que haya a medias desde entonces sí es de la puesta en marcha.
        ya = set(m["modalidades"].values())
        estaban = {**(m["perfil"].get("previos") or {}),
                   **{i: _a_medias(catalogo.candidato(i)) for i in elegidas.values() if i not in ya}}
        m["perfil"] = {**m["perfil"], "previos": estaban}
        nuevas = [{"id": x["id"], "revision": x["revision"], "sha256": x["sha256"], "bytes": x["bytes"],
                   "aceptada_en": ahora} for x in p["licencias"] if x["id"] in aceptadas_ahora]
        sustituidas = {x["id"] for x in nuevas}
        m.update(generado=ahora, motores={"permitidos": ids, "requeridos": ids},
                 licencias=[x for x in m["licencias"] if x["id"] not in sustituidas] + nuevas,
                 modalidades={**m["modalidades"], **elegidas},
                 pines={**m["pines"], **{i: catalogo.huella([catalogo.candidato(i)]) for i in elegidas.values()}})
        _escribir(m)
        _anotar_licencias_de_motor(elegidas.values())
        for capacidad in elegidas:
            journal.registrar_cambio(contrato.ruta_journal(), f"capacidad:{capacidad}", "planificada",
                                     motivo="la persona lo eligió")
    return m


def _anotar_licencias_de_motor(candidatos) -> None:
    """Un repo que su motor exige aceptar en este Mac queda aceptado con el mismo sí: no se pregunta dos veces."""
    from . import descargas
    for repo in {p["fuente"]["repo"] for i in candidatos for p in catalogo.piezas(catalogo.candidato(i))}:
        if descargas.ficha_licencia_pesos(repo):
            descargas.registrar_aceptacion_local(repo, "puesta en marcha")


def _escribir(m: dict) -> None:
    m = contrato.validar_manifiesto(m)
    m["perfil"] = {**m["perfil"], "sello": firmas.sellar(_sellado(m))}
    contrato.guardar(contrato.ruta_manifiesto(), m)


def anotar_salida(capacidad: str, salida: dict) -> None:
    """Guarda lo que se hizo con la capacidad recién instalada (la respuesta, la imagen, la voz)."""
    with _cerrojo():
        m = leer()
        if m and capacidad in m["modalidades"]:
            m["salidas"] = {**m["salidas"], capacidad: salida}
            contrato.guardar(contrato.ruta_manifiesto(), m)


def retirar(capacidades: list[str]) -> dict | None:
    """Quita del plan lo que la persona ya no quiere. Reducir lo aceptado no necesita otra firma, tampoco si el sello ya no
    vale; en ese caso no se renueva, y lo que quede sigue pendiente de confirmar."""
    with _cerrojo():
        m = leer()
        if not m:
            return m
        sellado = vigente(m)
        m["modalidades"] = {k: v for k, v in m["modalidades"].items() if k not in capacidades}
        siguen = set(m["modalidades"].values())
        m["pines"] = {k: v for k, v in m["pines"].items() if k in siguen}
        m["perfil"] = {**m["perfil"], "previos": {k: v for k, v in (m["perfil"].get("previos") or {}).items() if k in siguen}}
        necesarios = {plan.motor_real(c["motor"]) for i in siguen if (c := catalogo.candidato(i))}
        m["motores"] = {k: [x for x in v if x in necesarios] for k, v in m["motores"].items()}
        if sellado:
            _escribir(m)
        else:
            contrato.guardar(contrato.ruta_manifiesto(), contrato.validar_manifiesto(m))
        for capacidad in capacidades:
            journal.registrar_cambio(contrato.ruta_journal(), f"capacidad:{capacidad}", "retirada_por_el_usuario",
                                     motivo="la persona lo canceló")
    return m
