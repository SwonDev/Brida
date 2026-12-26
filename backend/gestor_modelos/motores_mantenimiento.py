"""Auditoría de mantenimiento del registro: canal efectivo, pin, congelación y esquema de cada motor."""

from __future__ import annotations

import os
import re
import shutil

from . import idioma, rutas, util

from .motores_registro import (
    CANAL_CONGELADA,
    CANAL_ESTABLE,
    CANAL_FIJADA,
    CANAL_VERIFICADA,
    COMMIT,
    INSTALADOS,
    MOTIVO_MINIMO,
    NOMBRE_SEGURO,
    SinMotor,
    VERSIONADOS_PERMITIDOS,
    VERSION_ESTABLE,
    _clave_version,
    _es_pre_release,
    _estable_o_compilacion,
    _fecha_iso,
    _sin_v,
    canal,
    congelacion,
    registro,
    resolver,
)
from .motores_vetos import SIN_FRENOS, _anotar_malo, activa_autorizada


def congelada(origen: dict | None) -> str | None:
    """Motivo documentado de una congelación explícita, o None si el motor sigue su canal."""
    datos = congelacion(origen)
    return datos["motivo"] if datos else None


def esta_fijado(m: dict) -> bool:
    """¿El motor se queda en una versión exacta en vez de seguir la última estable?"""
    if canal(m.get("origen")) in (CANAL_FIJADA, CANAL_CONGELADA):
        return True
    exacta = (m.get("mantenimiento") or {}).get("version")
    return m.get("gestion") == "actualizador" and exacta not in (None, "ultima_estable")


def motivo_fijacion(m: dict) -> str | None:
    """Por qué el motor no sigue la última versión, en el idioma de la persona; None si la sigue."""
    origen = m.get("origen")
    datos = congelacion(origen) or congelacion(origen, "fijacion")
    return datos["motivo"] if datos else None


def version_fijada_de(origen: dict | None, nombre: str = "motor") -> str | None:
    """Versión exacta de un canal `fijada` o `congelada`; None si no está fijado. Un commit es su propio pin y no
    necesita `version_fijada`. El canal fijado solo admite semver estable (una RC fijada es error de esquema);
    una congelación admite su pin exacto de build, siempre sin marcador de pre-release."""
    origen = origen or {}
    canal_m = canal(origen)
    if canal_m not in (CANAL_FIJADA, CANAL_CONGELADA):
        return None
    valor = origen.get("version_fijada")
    if valor is None and origen.get("tipo") == "github-commit":
        return None
    if not isinstance(valor, str):
        raise SinMotor(f"{nombre}: version_fijada no es una versión estable")
    if canal_m == CANAL_FIJADA:
        if not VERSION_ESTABLE.fullmatch(valor):
            raise SinMotor(f"{nombre}: el canal fijado solo admite una versión estable (semver); {valor!r} no lo es")
        return valor
    if VERSION_ESTABLE.fullmatch(valor) or (NOMBRE_SEGURO.fullmatch(valor) and not _es_pre_release(valor)):
        return valor
    raise SinMotor(f"{nombre}: version_fijada no es una versión estable ni un pin exacto sin pre-release")


def ultima_verificada_de(origen: dict | None, nombre: str = "motor") -> str | None:
    """Última versión que pasó el humo. En una entrada anterior la semilla era `version_fijada`."""
    origen = origen or {}
    valor = origen.get("ultima_verificada")
    if (
        valor is None
        and origen.get("version_fijada") is not None
        and canal(origen) in (CANAL_VERIFICADA, CANAL_FIJADA, CANAL_CONGELADA)
    ):
        valor = origen.get("version_fijada")
    if valor is None:
        return None
    if not isinstance(valor, str) or not NOMBRE_SEGURO.fullmatch(valor):
        raise SinMotor(f"{nombre}: ultima_verificada no es una etiqueta segura")
    if canal(origen) == CANAL_VERIFICADA and not _estable_o_compilacion(valor):
        raise SinMotor(f"{nombre}: ultima_verificada no es una versión estable para el canal «{CANAL_VERIFICADA}»")
    if _es_pre_release(valor):
        raise SinMotor(f"{nombre}: ultima_verificada no puede ser una pre-release")
    return _sin_v(valor)


def version_verificada(ident: str) -> str | None:
    """Última verificada efectiva: la del estado si avanzó tras el humo (solo en el canal verificada), la fijada en
    un pin o congelación, y nunca por debajo de `ultima_verificada`. Sin `v` inicial."""
    origen = (registro().get(resolver(ident)) or {}).get("origen") or {}
    canal_m = canal(origen)
    fijada = version_fijada_de(origen, ident)
    if canal_m in (CANAL_FIJADA, CANAL_CONGELADA):
        return _sin_v(fijada) if fijada is not None else ultima_verificada_de(origen, ident)
    semilla = ultima_verificada_de(origen, ident)
    if canal_m != CANAL_VERIFICADA:
        return semilla
    guardada = _sin_v(((util.leer_json(INSTALADOS, {}) or {}).get(ident) or {}).get("verificada"))
    if (
        guardada
        and _estable_o_compilacion(guardada)
        and (not semilla or _clave_version(guardada) >= _clave_version(semilla))
    ):
        return guardada
    return semilla


def _canal_movil(m: dict) -> bool:
    """¿Sigue el canal «última estable verificada»? (canal explícito o migrado, sin congelación)."""
    origen = m.get("origen") or {}
    try:
        return canal(origen) == CANAL_VERIFICADA and congelada(origen) is None
    except SinMotor:
        return False


CAMPOS_MANTENIMIENTO = ("estado", "fuente", "version", "verificacion", "rollback", "responsable")


MOTIVO_MANTENIMIENTO = "motivo"  # solo cabe con garantías insuficientes


CAMPO_CANAL_ESTABLE_EXCEPCIONAL = "canal_estable_excepcional"


DECLARACION_CANAL_LLAMA_CPP = {
    "tipo": "compilacion_b_verificada",
    "patron": "^b[0-9]{5,}$",
    "verificacion": "digest_asset_publicado",
    "prueba_humo": "metal",
}


ESTADOS_MANTENIMIENTO = ("verificado", "fijado", "externo", "sin_actualizador")


TIPOS_FUENTE = ("github_release", "feed_firmado", "pypi", "otro")


TIPOS_VERIFICACION = ("sha256_fijo", "digest_asset_publicado", "firma_ed25519", "commit_exacto")


SHA256_HEX = re.compile(r"[0-9a-f]{64}\Z")


REF_FUENTE = re.compile(r"(?:[A-Za-z0-9._-]+/[A-Za-z0-9._-]+|https://\S+)")


def _bin_actualizador(nombre: str) -> str:
    """Ruta de un updater declarado: la orden de Brida o, si no es suya, el programa del PATH."""
    propio = rutas.orden_propia(nombre)
    return propio if os.path.isfile(propio) else shutil.which(nombre) or propio


def mantenimiento(ident: str, catalogo: dict | None = None) -> dict:
    """Auditoría estructurada de un motor `actualizador` (tipada): fuente exacta, versión, verificación tipada,
    vuelta atrás y responsable, validada por tipo y no solo por texto. Sin verificación o sin vuelta atrás probada
    se marca `garantias: "insuficientes"` con su motivo y no se actualiza solo (`motivo_sin_automatico`). Falla
    cerrado si falta un campo, un tipo es desconocido o el updater declarado no existe."""
    reg = registro() if catalogo is None else catalogo
    m = reg.get(resolver(ident) if catalogo is None else ident)
    if not isinstance(m, dict) or m.get("gestion") != "actualizador":
        raise SinMotor(f"{ident}: no es un motor de gestión «actualizador»")
    datos = m.get("mantenimiento")
    if not isinstance(datos, dict):
        raise SinMotor(f"{ident}: mantenimiento debe declarar {', '.join(CAMPOS_MANTENIMIENTO)}")
    faltan = set(CAMPOS_MANTENIMIENTO) - set(datos)
    sobran = set(datos) - set(CAMPOS_MANTENIMIENTO) - {MOTIVO_MANTENIMIENTO, CAMPO_CANAL_ESTABLE_EXCEPCIONAL}
    if faltan or sobran:
        raise SinMotor(
            f"{ident}: mantenimiento debe declarar exactamente {', '.join(CAMPOS_MANTENIMIENTO)}"
            + (f"; sobran: {', '.join(sorted(sobran))}" if sobran else "")
            + (f"; faltan: {', '.join(sorted(faltan))}" if faltan else "")
        )
    if datos["estado"] not in ESTADOS_MANTENIMIENTO:
        raise SinMotor(f"{ident}: estado de mantenimiento desconocido: {datos['estado']!r}")
    fuente = datos["fuente"]
    if not isinstance(fuente, dict) or fuente.get("tipo") not in TIPOS_FUENTE:
        raise SinMotor(f"{ident}: mantenimiento.fuente es {{tipo: github_release|feed_firmado|pypi|otro, ref}}")
    ref = fuente.get("ref")
    if not isinstance(ref, str) or not REF_FUENTE.fullmatch(ref):
        raise SinMotor(f"{ident}: mantenimiento.fuente.ref es un repo (dueño/nombre) o una URL exacta: {ref!r}")
    version = datos["version"]
    if not isinstance(version, str) or not (
        version == "ultima_estable" or VERSION_ESTABLE.fullmatch(version) or COMMIT.fullmatch(version)
    ):
        raise SinMotor(f"{ident}: mantenimiento.version es «ultima_estable» o una versión exacta (semver o commit)")
    verificacion = datos["verificacion"]
    if verificacion is not None:
        if not isinstance(verificacion, dict) or verificacion.get("tipo") not in TIPOS_VERIFICACION:
            raise SinMotor(f"{ident}: mantenimiento.verificacion es {{tipo: {'|'.join(TIPOS_VERIFICACION)}}} o null")
        tipo = verificacion["tipo"]
        if tipo == "sha256_fijo" and not (
            isinstance(verificacion.get("valor"), str) and SHA256_HEX.fullmatch(verificacion["valor"])
        ):
            raise SinMotor(f"{ident}: la verificación sha256_fijo exige un «valor» sha256 de 64 hexadecimales")
        if tipo == "firma_ed25519" and not (
            (isinstance(verificacion.get("clave"), str) and verificacion["clave"].strip())
            or (isinstance(verificacion.get("referencia"), str) and verificacion["referencia"].strip())
        ):
            raise SinMotor(f"{ident}: la verificación firma_ed25519 exige la clave o la referencia del feed")
        if tipo == "commit_exacto" and not (
            isinstance(verificacion.get("referencia"), str) and verificacion["referencia"].strip()
        ):
            raise SinMotor(f"{ident}: la verificación commit_exacto exige la referencia de dónde sale el commit")
    rollback = datos["rollback"]
    if rollback is not None and (
        not isinstance(rollback, dict)
        or not isinstance(rollback.get("mecanismo"), str)
        or not rollback["mecanismo"].strip()
        or not isinstance(rollback.get("probado"), bool)
    ):
        raise SinMotor(f"{ident}: mantenimiento.rollback es {{mecanismo, probado: bool}} o null")
    responsable = datos["responsable"]
    if not isinstance(responsable, str) or not responsable.strip():
        raise SinMotor(f"{ident}: mantenimiento.responsable es obligatorio y no puede estar vacío")
    excepcion = datos.get(CAMPO_CANAL_ESTABLE_EXCEPCIONAL)
    if excepcion is not None:
        origen = m.get("origen") or {}
        if ident != "llamacpp":
            raise SinMotor(f"{ident}: el canal estable excepcional solo está permitido para llama.cpp")
        if excepcion != DECLARACION_CANAL_LLAMA_CPP:
            raise SinMotor("llamacpp: canal_estable_excepcional debe declarar la build b verificada con humo Metal")
        if (
            m.get("actualizador") != "runtimes-locales"
            or origen.get("tipo") != "github-release"
            or origen.get("repo") != "ggml-org/llama.cpp"
            or not isinstance(verificacion, dict)
            or verificacion.get("tipo") != "digest_asset_publicado"
        ):
            raise SinMotor("llamacpp: la excepción requiere el updater y el digest oficial de ggml-org/llama.cpp")
    insuficientes = verificacion is None or rollback is None or not rollback["probado"]
    motivo = datos.get(MOTIVO_MANTENIMIENTO)
    if insuficientes:
        if not isinstance(motivo, str) or not motivo.strip():
            raise SinMotor(
                f"{ident}: sin verificación o sin vuelta atrás probada, las garantías son insuficientes "
                "y exigen su motivo"
            )
    elif motivo is not None:
        raise SinMotor(f"{ident}: el motivo de mantenimiento solo cabe con garantías insuficientes")
    script = m.get("actualizador")
    if datos["estado"] != "sin_actualizador":
        if not isinstance(script, str) or not os.path.isfile(_bin_actualizador(script)):
            raise SinMotor(f"{ident}: el actualizador declarado ({script!r}) no existe; no se activa")
    salida = {**datos, "garantias": "insuficientes" if insuficientes else "suficientes"}
    if insuficientes:
        salida[MOTIVO_MANTENIMIENTO] = motivo.strip()
    return salida


def canal_estable_excepcional(ident: str, catalogo: dict | None = None) -> dict | None:
    """Excepción tipada al canal estable, solo para builds llama.cpp con digest, humo Metal y rollback probado."""
    if ident != "llamacpp":
        return None
    datos = mantenimiento(ident, catalogo)
    declaracion = datos.get(CAMPO_CANAL_ESTABLE_EXCEPCIONAL)
    if declaracion is None or datos["garantias"] != "suficientes":
        return None
    return dict(declaracion)


def motivo_sin_automatico(ident: str, catalogo: dict | None = None) -> str | None:
    """Por qué este motor no se actualiza solo, o None si puede. Es la puerta única de los actualizadores, del
    autopiloto y de la ficha: un motor `actualizador` sin verificación o sin vuelta atrás PROBADA, con la auditoría
    inválida o sin updater solo se actualiza con una acción manual explícita, y también cualquiera que la persona
    haya decidido usar pese a un veto. Los demás motores de «registro» llevan su propia verificación (hash o commit)
    y un ident fuera del registro no se juzga aquí."""
    if activa_autorizada(ident):
        return idioma.texto("motor_en_uso_por_decision")
    reg = registro() if catalogo is None else catalogo
    m = reg.get(resolver(ident) if catalogo is None else ident)
    if not isinstance(m, dict) or m.get("gestion") != "actualizador" or ident in SIN_FRENOS:
        return None
    try:
        datos = mantenimiento(ident, catalogo)
    except SinMotor as e:
        return str(e)
    if datos["garantias"] == "insuficientes":
        return datos[MOTIVO_MANTENIMIENTO]
    if datos["estado"] not in ("verificado", "fijado"):
        return f"su estado de mantenimiento es «{datos['estado']}»"
    return None


def solo_manual(ident: str, instalada: str, argumentos: list[str]) -> str | None:
    """Puerta de los actualizadores propios: el motivo por el que esta pasada no sustituye la versión instalada, o
    None. La primera instalación y la acción explícita del usuario (`--manual`) no se bloquean."""
    if not instalada or "--manual" in argumentos:
        return None
    return motivo_sin_automatico(ident)


def descarte(entrada: dict) -> dict | None:
    """Descarte estructurado de una entrada (`rvc`): motivo, desde y responsable. Un `descartado: true` antiguo
    migra con su nota como motivo; cualquier descarte sin motivo técnico falla cerrado."""
    valor = entrada.get("descartado") if isinstance(entrada, dict) else None
    if valor is None or valor is False:
        return None
    if valor is True:
        motivo = str(entrada.get("nota") or "").strip()
        if len(motivo) < MOTIVO_MINIMO:
            raise SinMotor("descartado: un descarte antiguo necesita su nota como motivo (mínimo técnico)")
        return {"motivo": motivo, "desde": None, "responsable": None}
    if not isinstance(valor, dict):
        raise SinMotor("descartado: objeto {motivo, desde, responsable} o true con nota")
    motivo = valor.get("motivo")
    if not isinstance(motivo, str) or len(motivo.strip()) < MOTIVO_MINIMO:
        raise SinMotor(f"descartado.motivo: mínimo {MOTIVO_MINIMO} caracteres")
    desde = _fecha_iso(valor.get("desde"), "descartado.desde")
    responsable = valor.get("responsable")
    if responsable is not None and (not isinstance(responsable, str) or not responsable.strip()):
        raise SinMotor("descartado.responsable, si está, no puede estar vacío")
    return {
        "motivo": motivo.strip(),
        "desde": desde,
        "responsable": responsable.strip() if isinstance(responsable, str) else None,
    }


def esquema(ident: str, catalogo: dict | None = None) -> dict:
    """Valida y devuelve los campos del origen (canal, version_fijada, ultima_verificada, congelada y fijacion), la
    auditoría de mantenimiento y el descarte estructurado. Las reglas de pin solo se exigen a los `registro`."""
    reg = registro() if catalogo is None else catalogo
    clave = resolver(ident) if catalogo is None else ident
    m = reg.get(clave)
    if not isinstance(m, dict):
        raise SinMotor(f"{ident}: no está en el registro")
    versionado_m = m.get("versionado")
    if versionado_m is not None and versionado_m not in VERSIONADOS_PERMITIDOS:
        raise SinMotor(f"{clave}: versionado desconocido: {versionado_m!r}; admitidos: {', '.join(VERSIONADOS_PERMITIDOS)}")
    origen = m.get("origen") or {}
    canal_m = canal(origen)
    salida = {
        "id": clave,
        "gestion": m.get("gestion"),
        "canal": canal_m,
        "version_fijada": version_fijada_de(origen, clave),
        "ultima_verificada": ultima_verificada_de(origen, clave),
        "congelada": congelacion(origen),
        "fijacion": congelacion(origen, "fijacion"),
    }
    explicado = salida["congelada"] or salida["fijacion"]
    if esta_fijado(m) and not explicado and not m.get("bloqueo") and not m.get("retirado"):
        raise SinMotor(f"{clave}: un motor fijado explica por qué en origen.fijacion o sigue la última estable")
    if salida["fijacion"] and (salida["congelada"] or not esta_fijado(m)):
        raise SinMotor(f"{clave}: origen.fijacion solo cabe en un motor fijado")
    if m.get("gestion") == "registro":
        if canal_m == CANAL_ESTABLE and (origen.get("version_fijada") is not None or salida["congelada"]):
            raise SinMotor(f"{clave}: el canal estable no admite version_fijada ni congelada")
        if canal_m == CANAL_FIJADA:
            if salida["version_fijada"] is None:
                commit = origen.get("commit")
                if (
                    origen.get("tipo") != "github-commit"
                    or not isinstance(commit, str)
                    or not re.fullmatch(r"[0-9a-f]{40}", commit)
                ):
                    raise SinMotor(f"{clave}: el canal fijado exige version_fijada o un commit de 40 hexadecimales")
            if salida["congelada"] is not None:
                raise SinMotor(f"{clave}: el canal fijado no puede estar además congelado")
        if canal_m == CANAL_VERIFICADA:
            if salida["ultima_verificada"] is None:
                raise SinMotor(f"{clave}: el canal {CANAL_VERIFICADA} exige ultima_verificada")
            if salida["congelada"] is not None:
                raise SinMotor(f"{clave}: el canal {CANAL_VERIFICADA} no puede estar congelado")
        if canal_m == CANAL_CONGELADA and (salida["congelada"] is None or salida["version_fijada"] is None):
            raise SinMotor(f"{clave}: una congelación exige congelada con motivo y version_fijada")
    if m.get("gestion") == "actualizador":
        salida["mantenimiento"] = mantenimiento(clave, catalogo)
    datos_descarte = descarte(m)
    if datos_descarte is not None:
        salida["descarte"] = datos_descarte
    return salida


def retirar_version(ident: str, version: str, vuelve_a: str | None = None) -> None:
    """Tras una vuelta atrás decidida por la persona: la versión retirada no se reinstala sola (queda anotada como
    mala) y la «última verificada» vuelve a la que queda activa. Sin esto la pasada horaria deshacería la vuelta."""
    _anotar_malo(ident, version, "retirada por la persona tras una vuelta atrás", causa="persona")
    inst = util.leer_json(INSTALADOS, {}) or {}
    if vuelve_a and isinstance(inst.get(ident), dict) and "verificada" in inst[ident]:
        inst[ident] = {
            **{k: v for k, v in inst[ident].items() if k != "verificada_anterior"},
            "verificada": _sin_v(vuelve_a),
        }
        util.guardar_json(INSTALADOS, inst)
