"""Registro de claves de Brida, su sellado por el operador y el ancla externa que fija principal, generación y libro de nonces."""
from __future__ import annotations

import base64
import contextlib
import datetime
import hashlib
import json
import math
import os
import plistlib
import re
import subprocess
import time

from . import rutas

from . import firmas_nucleo as nucleo
from .firmas_nucleo import (
    ACCIONES,
    ALGORITMO,
    AMBITO_REAL,
    AMBITO_SIN_ASIGNAR,
    CAMPOS_SELLO,
    CLAVE_BARRERA,
    ESTADO,
    MAX_CLAVES_BRIDA,
    NONCES,
    PREFIJO_OPERADOR_REVOCAR,
    PREFIJO_SELLO_REGISTRO,
    RE_HUELLA,
    RE_NONCE,
    VERSION_REGISTRO,
    VIDA_NONCE_S,
    _crear_registro,
    _entrada_clave,
    _fecha_caducidad_valida,
    _guardar_json_firmas,
    _igual,
    _leer_estado_json,
    _momento,
    _validar_entrada_clave,
    mensaje,
    mensaje_dominio,
)
from .firmas_almacen import (
    _cerrojo_firmas,
)
from .firmas_ranuras import (
    raiz_ranura,
)


def _registro(*, verificar_sello: bool = True) -> dict:
    """El registro de claves validado. Solo la AUSENCIA del archivo es «registro vacío».

    JSON dañado, versión que no es un entero exacto, esquema que no cuadra, una secundaria con permisos sin el sello del
    operador o un sello que no verifica lanzan ValueError: quien llama falla cerrado y nunca lo trata como primera alta.
    `verificar_sello=False` SOLO lo usa la recuperación de un registro de operador dañado para localizar la principal
    que debe avalarlo (sin operador legible el sello no se puede comprobar); el resultado no autoriza ninguna firma.
    """
    bruto = _leer_estado_json(rutas.estado_firmas(ESTADO))
    if bruto is None:
        return _registro_vacio()
    if not isinstance(bruto, dict) or not bruto:
        raise ValueError("registro de claves no válido")

    # Compatibilidad de lectura: la instalación anterior guardaba una sola clave en la raíz.
    if "claves" not in bruto:
        if set(bruto) - {"clave_publica", "huella_clave", "registrada_el"}:
            raise ValueError("registro de claves no válido")
        publicada = bruto.get("clave_publica")
        if publicada is None:
            if bruto.get("huella_clave") or bruto.get("registrada_el"):
                raise ValueError("registro de claves no válido")
            return _registro_vacio()
        der = nucleo._der_clave(publicada)
        if not der:
            raise ValueError("registro de claves no válido")
        huella = nucleo._huella_clave(der)
        if bruto.get("huella_clave") not in (None, huella):
            raise ValueError("registro de claves no válido")
        registrada = bruto.get("registrada_el") or time.strftime("%F %T")
        entrada = _entrada_clave("Brida instalada", publicada, huella, registrada,
                                 ambito=AMBITO_REAL, acciones=list(ACCIONES))
        return _crear_registro([entrada], huella)

    campos = {"version_registro", "huella_principal", "clave_publica", "huella_clave", "registrada_el",
              "registrada_alguna_vez", "claves", "generacion", "sello"}
    version = bruto.get("version_registro")
    # Entero exacto: en Python `True == 1` y `3.0 == 3`.
    if set(bruto) - campos or type(version) is not int or version not in (2, VERSION_REGISTRO):
        raise ValueError("registro de claves no válido")
    if version == 2 and {"generacion", "sello"} & set(bruto):
        raise ValueError("registro de claves no válido")
    generacion = bruto.get("generacion", 0)
    if type(generacion) is not int or generacion < 0:
        raise ValueError("registro de claves no válido")
    claves_raw = bruto.get("claves")
    if not isinstance(claves_raw, list) or len(claves_raw) > MAX_CLAVES_BRIDA:
        raise ValueError("registro de claves no válido")
    principal_fp = bruto.get("huella_principal")
    if principal_fp is not None and (not isinstance(principal_fp, str) or not RE_HUELLA.fullmatch(principal_fp)):
        raise ValueError("registro de claves no válido")
    claves = [_validar_entrada_clave(x, version=version) for x in claves_raw]
    if version == 2:
        claves = [_migrar_entrada_v2(x, principal_fp) for x in claves]
    huellas = [x["huella_clave"] for x in claves]
    if len(huellas) != len(set(huellas)):
        raise ValueError("registro de claves no válido")
    principal = next((x for x in claves if _igual(x["huella_clave"], principal_fp)), None) if principal_fp else None
    if principal_fp and (not principal or principal["estado"] != "activa"):
        raise ValueError("registro de claves no válido")
    alias = (bruto.get("clave_publica"), bruto.get("huella_clave"), bruto.get("registrada_el"))
    esperado = ((principal["clave_publica"], principal["huella_clave"], principal["registrada_el"])
                if principal else (None, None, None))
    if alias != esperado:
        raise ValueError("registro de claves no válido")
    alguna_vez = bruto.get("registrada_alguna_vez", bool(claves))
    if not isinstance(alguna_vez, bool) or (claves and not alguna_vez):
        raise ValueError("registro de claves no válido")
    # Ninguna secundaria activa se presenta como «Brida instalada» con permisos: la identidad es la huella principal.
    for x in claves:
        if x is not principal and x["estado"] == "activa" and x["etiqueta"] == "Brida instalada" \
                and x["ambito"]["tipo"] != "sin_asignar":
            raise ValueError("registro de claves no válido")
    registro = _crear_registro(claves, principal_fp, alguna_vez=alguna_vez, generacion=generacion)
    # Con el ancla, la generación del registro debe ser exactamente la anclada. Restaurar una copia sellada anterior
    # (por ejemplo, previa a una revocación) la deja por detrás y el registro no vale.
    try:
        anclada = _generacion_anclada()
    except ErrorAncla as exc:
        raise ValueError(f"no se pudo comprobar la generación anclada del registro: {exc}") from exc
    if anclada is not None and generacion != anclada:
        raise ValueError(f"la generación del registro ({generacion}) no es la anclada en Brida ({anclada}): registro "
                         "restaurado o editado; recupéralo con firma brida recuperar")
    sello = bruto.get("sello")
    if not verificar_sello:
        return registro
    if sello is not None:
        _verificar_sello(registro, sello)
        registro["sello"] = sello
    elif _necesita_sello(registro):
        raise ValueError("el registro concede permisos a claves secundarias sin el sello del operador")
    return registro


def _registro_vacio() -> dict:
    return _crear_registro([], None, alguna_vez=False)


def _suelo_reloj() -> datetime.datetime | None:
    """La hora más alta ya vista al aceptar firmas (ledger de nonces), o None si no hay ninguna.

    Las marcas solo crecen: aunque el reloj del sistema retroceda, la caducidad se mide contra esta hora. Un ledger
    dañado lanza ValueError.
    """
    datos = _leer_nonces()
    marcas = [v for v in datos.values()]
    return datetime.datetime.fromtimestamp(max(marcas), datetime.timezone.utc) if marcas else None


def _ahora_monotono(suelo: datetime.datetime | None = None) -> datetime.datetime:
    """max(reloj, hora ya vista en el ledger, `suelo` autenticado —la fecha del sello del operador)."""
    candidatos = [nucleo._ahora()]
    visto = _suelo_reloj()
    if visto is not None:
        candidatos.append(visto)
    if suelo is not None:
        candidatos.append(suelo)
    return max(candidatos)


def _caducada(texto: str | None, suelo: datetime.datetime | None = None) -> bool:
    if texto is None:
        return False
    if not _fecha_caducidad_valida(texto):
        return True
    try:
        return _ahora_monotono(suelo) >= _momento(texto)
    except (OSError, ValueError, rutas.SinNvme):
        return True   # sin una hora fiable, la clave con caducidad se da por caducada


def _migrar_entrada_v2(clave: dict, principal_fp: str | None) -> dict:
    """v2 → v3: solo la entrada cuya huella ES la principal (y activa) recibe el ámbito real y todas las acciones.

    La etiqueta no concede nada: una segunda «Brida instalada» queda sin ámbito como cualquier otra.
    """
    if principal_fp and clave["estado"] == "activa" and _igual(clave["huella_clave"], principal_fp):
        return {**clave, "ambito": dict(AMBITO_REAL), "acciones": list(ACCIONES), "caduca_el": None}
    return {**clave, "ambito": dict(AMBITO_SIN_ASIGNAR), "acciones": [], "caduca_el": None}


def _motivo_permiso(clave: dict, accion: str, ambito: dict,
                    suelo: datetime.datetime | None = None) -> str | None:
    propio = clave.get("ambito")
    if not isinstance(propio, dict) or propio.get("tipo") == "sin_asignar":
        return "la clave no tiene ámbito asignado; el operador debe autorizar sus acciones y ámbito"
    if propio != ambito:
        return "el ámbito de la clave no coincide con el contexto de la operación"
    if accion not in clave.get("acciones", []):
        return f"la acción «{accion}» está fuera del alcance de la clave"
    if _caducada(clave.get("caduca_el"), suelo):
        return "la clave está caducada"
    return None


def _registro_preparado(registro: dict, sello: dict | None) -> dict:
    """El registro normalizado que se va a publicar. Si concede permisos a secundarias exige un sello válido para
    ESTE contenido (huella canónica y generación); si no, se publica sin sello. ValueError si no cumple."""
    preparado = _crear_registro(
        registro["claves"],
        registro.get("huella_principal"),
        alguna_vez=registro.get("registrada_alguna_vez", bool(registro["claves"])),
        generacion=registro.get("generacion", 0),
    )
    if sello is not None:
        _verificar_sello(preparado, sello)
        preparado["sello"] = sello
    elif _necesita_sello(preparado):
        raise ValueError("el registro concede permisos a claves secundarias y no lleva el sello del operador")
    return preparado


def _guardar_registro(registro: dict, sello: dict | None = None) -> None:
    _guardar_json_firmas(rutas.estado_firmas(ESTADO), _registro_preparado(registro, sello), 0o600)


# ── Sello del registro ────────────────────────────────────────────────────────────────────────────── Modelo de
# amenaza: otro proceso del mismo usuario puede reescribir los JSON (0600 no lo impide). Toda secundaria con permisos
# exige que el registro COMPLETO lleve el sello del operador: su firma sobre la huella canónica del registro (todas las
# claves, estados, ámbitos, acciones, caducidades, principal y generación). El operador solo puede sellar si su clave
# tiene el AVAL de la clave principal actual (la firma de Brida sobre `operador.registrar` y la huella del operador):
# reescribir `firma-operador.json` con otra clave y volver a sellar no basta. Sin secundarias con permisos el registro
# vale sin sello (alta inicial, migración v2, rotación). Límite: sin un ancla fuera de los archivos del usuario (Secure
# Enclave), sustituir TODO el estado equivale a reinstalar y volver a un estado sellado anterior es posible.
_SELLOS_VERIFICADOS: set[str] = set()


def _canonico_registro(registro: dict) -> bytes:
    base = _crear_registro(registro["claves"], registro.get("huella_principal"),
                           alguna_vez=registro.get("registrada_alguna_vez", bool(registro["claves"])),
                           generacion=registro.get("generacion", 0))
    return json.dumps(base, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def huella_registro(registro: dict) -> str:
    """Huella canónica del registro (sin el sello): lo que firma el operador al sellarlo."""
    return "sha256:" + hashlib.sha256(_canonico_registro(registro)).hexdigest()


def _necesita_sello(registro: dict) -> bool:
    principal = registro.get("huella_principal") or ""
    return any(x["estado"] == "activa" and not _igual(x["huella_clave"], principal)
               and x["ambito"]["tipo"] != "sin_asignar" for x in registro["claves"])


def _aval_valido(operador: dict, principal: dict | None) -> bool:
    """¿La clave de operador tiene el aval (firma `operador.registrar`) de ESTA clave principal?"""
    aval = operador.get("aval_principal")
    if principal is None or not isinstance(aval, dict) or not _igual(aval.get("huella_principal"),
                                                                     principal["huella_clave"]):
        return False
    der = nucleo._der_clave(principal["clave_publica"])
    huella_op = str(operador.get("huella_clave"))
    firmado = (mensaje_dominio("real", "operador.registrar", huella_op, aval["fecha"], aval["nonce"])
               if aval.get("dominio") == "real" else
               mensaje(("operador.registrar", huella_op), aval["fecha"], aval["nonce"]))
    return bool(der) and nucleo._verificar_firma(der, firmado, aval["valor"])


def _verificar_sello(registro: dict, sello) -> None:
    """ValueError salvo que `sello` sea la firma del operador avalado sobre este registro exacto.

    Se verifica la firma sin pasar por el ledger de nonces ni por la ventana de ±10 min: el sello se relee cada vez.
    """
    if not isinstance(sello, dict) or set(sello) != CAMPOS_SELLO or sello.get("firmante") != "operador" \
            or sello.get("algoritmo") != ALGORITMO or not _fecha_caducidad_valida(sello.get("fecha")) \
            or not RE_NONCE.fullmatch(str(sello.get("nonce") or "")) or not isinstance(sello.get("valor"), str):
        raise ValueError("el sello del registro de claves no es válido")
    operador = nucleo._registro_operador()
    der_operador = nucleo._der_clave(operador.get("clave_publica"))
    if not der_operador or not _igual(sello["huella_operador"], operador.get("huella_clave")):
        raise ValueError("el sello del registro no es de la clave de operador registrada")
    principal_fp = registro.get("huella_principal")
    principal = next((x for x in registro["claves"] if _igual(x["huella_clave"], principal_fp)), None) \
        if principal_fp else None
    huella = huella_registro(registro)
    cache = hashlib.sha256(json.dumps([huella, sello, operador.get("clave_publica"), operador.get("aval_principal")],
                                      sort_keys=True).encode("utf-8")).hexdigest()
    if cache in _SELLOS_VERIFICADOS:
        return
    if not _aval_valido(operador, principal):
        raise ValueError("la clave de operador no tiene el aval de la clave principal actual; no puede sellar")
    partes = (huella, str(registro.get("generacion", 0)))
    if not nucleo._verificar_firma(der_operador, mensaje(partes, sello["fecha"], sello["nonce"], PREFIJO_SELLO_REGISTRO),
                            sello["valor"]):
        raise ValueError("el sello del registro no corresponde a su contenido")
    _SELLOS_VERIFICADOS.add(cache)


def sello_requerido(registro: dict) -> dict:
    """Lo que debe firmar el operador (`gestor-operador firmar-registro`) para sellar `registro`."""
    return {"huella_registro": huella_registro(registro), "generacion": registro.get("generacion", 0),
            "mensaje": f"{PREFIJO_SELLO_REGISTRO}\\n<huella_registro>\\n<generacion>\\n<fecha>\\n<nonce>"}


def _leer_nonces() -> dict:
    """El ledger de nonces: `{nonce: segundos UTC de su aceptación}` y, si la hay, `{"#barrera": segundos}`.

    Ausente → barrera en el instante actual: ninguna firma fechada en ese segundo o antes se acepta, así que borrar el
    ledger no reabre firmas consumidas. Dañado, de otro tipo o con entradas que no son nonces → ValueError: nada se acepta
    hasta `firma nonces reparar` con la firma del operador. El formato plano anterior sigue valiendo.
    """
    datos = _leer_estado_json(rutas.estado_firmas(NONCES))
    if datos is None:
        return {CLAVE_BARRERA: nucleo._ahora().timestamp()}
    if not isinstance(datos, dict):
        raise ValueError("el registro de nonces está dañado")
    for clave, valor in datos.items():
        if not (clave == CLAVE_BARRERA or RE_NONCE.fullmatch(clave)) or type(valor) not in (int, float) \
                or not math.isfinite(valor) or valor < 0:
            raise ValueError("el registro de nonces está dañado")
    return datos


def _iniciar_nonces() -> None:
    """Crea un ledger vacío si no existe. Solo en un alta inicial (no había nada que reutilizar)."""
    ruta = rutas.estado_firmas(NONCES)
    with _cerrojo_firmas(NONCES + ".lock"):
        try:
            rutas.leer_sensible(ruta)
        except FileNotFoundError:
            _guardar_json_firmas(ruta, {}, 0o600)


@contextlib.contextmanager
def _nonces():
    ruta = rutas.estado_firmas(NONCES)
    with _cerrojo_firmas(NONCES + ".lock"):
        datos = _leer_nonces()
        limite = nucleo._ahora().timestamp() - VIDA_NONCE_S
        usados = {k: v for k, v in datos.items() if k == CLAVE_BARRERA or v >= limite}
        # La marca más alta se conserva siempre aunque caduque: es el suelo del reloj.
        marcas = [(k, v) for k, v in datos.items() if k != CLAVE_BARRERA]
        if marcas:
            mayor = max(marcas, key=lambda kv: kv[1])
            usados.setdefault(*mayor)
        yield usados
        _guardar_json_firmas(ruta, usados, 0o600)


# ── Ancla externa ────────────────────────────────────────────────────────────── Amenaza: un proceso del mismo
# usuario borra o sustituye `firma-brida.json` y `firma-nonces.json` y llama a la CLI. Lo que el backend lee de esos
# archivos no puede probar nada frente a él. El ancla vive en el elemento `ancla` del llavero de Brida, que solo la
# app instalada puede leer (ACL de la app): guarda la huella de la principal, la generación del registro, la
# generación y la huella del ledger, la fecha más alta consumida y el último nonce consumido. El backend la consulta
# ejecutando el modo auxiliar de la Brida instalada, cuya firma de código está fijada aquí, en el código, no en un
# archivo ni en el entorno. Reglas:
# - El auxiliar es público (cualquier proceso puede ejecutarlo): `atestar` no exige nada; `alta`, `avanzar`,
#   `reiniciar` y `avanzar_registro` exigen la prueba firmada que se consume (`_prueba`: mensaje exacto y firma de la
#   principal, v2 «real» o rotación, o de un operador con el aval de la principal). El auxiliar verifica la prueba con
#   su clave activa, que el nonce no está en el ledger anclado (que recibe en bytes), que el ledger nuevo deriva de él
#   y que la generación es la anclada + 1. Nunca firma por encargo.
# - El alta inicial solo procede sin ancla y con la prueba de la clave nueva (`alta`: v2 «real» de `firma.brida.alta`
#   sobre su huella); con el ancla ya dada de alta, el registro solo puede volver a contener esa misma principal. Una
#   principal del registro distinta de la anclada invalida toda firma.
# - Cada firma aceptada avanza el ancla ANTES de escribir el ledger (también en el alta). Si el ledger no coincide con
#   la huella anclada (restaurado, editado o borrado), la firma se rechaza y el ledger se reinicia con una barrera ≥
#   la fecha más alta consumida, también anclada antes de publicarse.
# - Registro: todo cambio de permisos o de estado (alta o revocación de secundarias, alcance, rotación, recuperación)
#   publica la generación anclada + 1 solo después de que el ancla avance con la prueba recién consumida
#   (`avanzar_registro`, una vez por prueba); `_registro()` rechaza un registro cuya generación no sea la anclada.
# - Sin respuesta del ancla no se acepta ninguna firma ni se publica nada.
# En el sandbox de pruebas (GESTOR_PRUEBA) todo el estado está aislado y no hay ancla salvo la que el test inyecta en
# el propio proceso (`_PROVEEDOR_ANCLA`); las ranuras de pruebas tampoco se anclan (su estado vive en la ranura).
#
# Qué Brida se consulta: la que contiene este código (`rutas.app_contenedora`), nunca otra elegida por ruta. Su
# requisito de firma sale de la identidad que lleva sellada en el Info.plist, así que cada quien firma con la suya:
# - Con certificado (equipo de Apple o propio), las claves están en el llavero y solo vale instalada en Aplicaciones y
#   con el HOME de la cuenta.
# - Ad hoc, las claves están en archivos de la persona y los registros de firma van aparte (`rutas.firma_local`). Las
#   confirmaciones funcionan igual, pero un proceso de la misma cuenta podría leer esa clave: Ajustes lo explica. Una
#   Brida firmada nunca consulta esa clave ni esos registros.
CODESIGN = "/usr/bin/codesign"
VARIABLE_MODO_ANCLA = "BRIDA_ANCLA_FIRMA"
VERSION_ANCLA = 2   # Mutaciones con prueba firmada, fecha máxima y último nonce
ACCION_ALTA = "firma.brida.alta"   # prueba del alta inicial: la firma v2 «real» de la clave nueva sobre su huella
# Medido: codesign ~0,16 s y arranque del modo auxiliar ~0,2 s. Cada paso (codesign y cada llamada al auxiliar)
# tiene este plazo y, al agotarlo, lanza ErrorAncla: la orden falla cerrado. Una firma hace varias llamadas (atestar
# de cada lectura del registro, atestar y avanzar del ledger, y avanzar_registro si cambia el registro), así que con
# un auxiliar colgado el peor caso es la suma de esos pasos, no 10 s.
PLAZO_ANCLA_S = 10
RE_HUELLA_LEDGER = re.compile(r"sha256:[0-9a-f]{64}")
_PROVEEDOR_ANCLA = None   # solo los tests lo sustituyen, dentro de su proceso
# Marca que el bundle firmado de Brida declara en su Info.plist cuando su binario trae el modo auxiliar de esta versión
# del contrato. Sin ella no se ejecuta la Brida instalada (una versión anterior arrancaría la app completa).
CLAVE_PLIST_ANCLA = "BridaAnclaFirma"


class _SinAncla:
    """Centinela de pruebas: `firmas_registro._PROVEEDOR_ANCLA = firmas_registro.SIN_ANCLA` dentro del propio proceso = sin ancla.

    Solo se puede fijar con código en el proceso (nunca por entorno ni por archivo): quien ya ejecuta código propio no
    necesita al backend para nada. Lo usan los subprocesos de prueba que simulan producción con un HOME sintético.
    """


SIN_ANCLA = _SinAncla()
_FIRMA_BRIDA_COMPROBADA = None   # (ruta, dispositivo, inodo, mtime, tamaño) ya verificados en este proceso
_ULTIMA_PRUEBA = None   # prueba de la última firma consumida en este proceso: la única que puede avanzar el registro


class ErrorAncla(Exception):
    """El ancla no respondió, respondió algo inválido o rechazó la operación: se falla cerrado."""


def _proveedor_ancla():
    # Un backend de ranura opera solo con datos de la ranura: nunca consulta ni avanza el ancla real (ni ejecuta la
    # Brida instalada). Si la detección de la ranura falla, se sigue anclando (fallo cerrado).
    if _contexto_ranura():
        return None
    if _PROVEEDOR_ANCLA is SIN_ANCLA:
        return None
    if _PROVEEDOR_ANCLA is not None:
        return _PROVEEDOR_ANCLA
    if rutas.PRUEBA:
        return None
    return _ancla_brida_propia


def _contexto_ranura() -> bool:
    try:
        return raiz_ranura() is not None
    except (ValueError, OSError, rutas.SinNvme):
        return False


def _requisito_firma(identidad: dict) -> str:
    """Requisito de `codesign` que solo cumple una Brida firmada con la identidad que ella misma declara."""
    requisito = f'identifier "{identidad["identificador"]}"'
    if identidad["tipo"] == "equipo":
        requisito += f' and anchor apple generic and certificate leaf[subject.OU] = "{identidad["valor"]}"'
    elif identidad["tipo"] in ("certificado", "proyecto"):
        requisito += f' and certificate leaf = H"{identidad["valor"]}"'
    return requisito


def _brida_propia() -> tuple[str, dict, dict]:
    """(app, identidad, entorno del auxiliar) de la Brida que contiene este código. ErrorAncla si no puede anclar."""
    app = rutas.app_contenedora()
    if app is None:
        raise ErrorAncla("este backend no está dentro de una Brida.app: no hay claves que consultar (fallo cerrado)")
    identidad = rutas.identidad_firma(app)
    if identidad is None:
        raise ErrorAncla("esta Brida no declara con qué identidad se firmó: vuelve a instalarla")
    hogar = os.environ.get("HOME") or ""
    entorno = {"PATH": "/usr/bin:/bin", "HOME": rutas.H_CANONICO, VARIABLE_MODO_ANCLA: "1"}
    if identidad["tipo"] in rutas.IDENTIDADES_SIN_LLAVERO:
        # La app resuelve su carpeta personal con CoreFoundation, que no mira HOME: se le indica la misma que usa esto.
        return app, identidad, {**entorno, "HOME": rutas.H, "CFFIXED_USER_HOME": rutas.H}
    if not hogar or os.path.realpath(hogar) != os.path.realpath(rutas.H_CANONICO):
        raise ErrorAncla("HOME no es la carpeta de la cuenta: no se consulta la Brida instalada (fallo cerrado)")
    if os.path.dirname(app) not in rutas.CARPETAS_APLICACIONES:
        raise ErrorAncla("esta Brida no está en Aplicaciones: muévela allí para confirmar acciones")
    return app, identidad, entorno


def _ancla_brida_propia(orden: str, datos: dict) -> dict:
    """Ejecuta el modo auxiliar de la Brida que contiene este código, tras comprobar su firma.

    Con certificado no se ejecuta nada (ni `codesign`) si HOME no es la carpeta de la cuenta: la app lanza el backend
    con ese HOME, y uno sintético solo puede fallar cerrado. Tampoco se ejecuta un bundle cuyo Info.plist (sellado por
    la firma) no declare el modo auxiliar de esta versión: una Brida anterior abriría la app completa en cada consulta.
    """
    app, declarada, entorno = _brida_propia()
    ejecutable = os.path.join(app, "Contents", "MacOS", "Brida")
    try:
        info = os.stat(ejecutable)
        identidad = (app, info.st_dev, info.st_ino, info.st_mtime_ns, info.st_size)
        if _FIRMA_BRIDA_COMPROBADA != identidad:
            # «symlinks» y no todo «--strict»: lo que se quita es rechazar datos del Finder, y la persona puede haberle
            # puesto a la app un icono de la colección. El sello, los enlaces y el requisito se exigen igual.
            comprobacion = subprocess.run([CODESIGN, "--verify", "--strict=symlinks",
                                           f"-R={_requisito_firma(declarada)}", app],
                                          capture_output=True, text=True, timeout=PLAZO_ANCLA_S,
                                          env={"PATH": "/usr/bin:/bin"})
            if comprobacion.returncode != 0:
                raise ErrorAncla("la Brida instalada no tiene la firma de código esperada")
            globals()["_FIRMA_BRIDA_COMPROBADA"] = identidad
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as archivo:
            version = plistlib.load(archivo).get(CLAVE_PLIST_ANCLA)
        if type(version) is not int or version != VERSION_ANCLA:
            raise ErrorAncla(f"la Brida instalada no trae el modo auxiliar del ancla v{VERSION_ANCLA}; "
                             "instala la versión de Brida que lo incluye")
        r = subprocess.run([ejecutable], input=json.dumps({"orden": orden, **datos}), capture_output=True,
                           text=True, timeout=PLAZO_ANCLA_S, env=entorno)
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:   # plist ilegible: ValueError
        raise ErrorAncla(f"no se pudo consultar a la Brida instalada ({type(exc).__name__})") from exc
    lineas = [x for x in r.stdout.splitlines() if x.strip()]
    if not lineas:   # con error, el modo auxiliar sale con 1 pero responde `{"version":2,"error":…}`
        raise ErrorAncla(f"la Brida instalada no devolvió el ancla (salida {r.returncode})")
    try:
        return json.loads(lineas[-1])
    except ValueError as exc:
        raise ErrorAncla("la respuesta del ancla no es JSON") from exc


def _canon_ledger(datos: dict) -> str:
    """Texto canónico del ledger: lo que se ancla (su sha256) y lo que el auxiliar recibe tal cual, sin reserializar."""
    return json.dumps(datos, sort_keys=True, separators=(",", ":"), ensure_ascii=True, allow_nan=False)


def _huella_ledger(datos: dict) -> str:
    return "sha256:" + hashlib.sha256(_canon_ledger(datos).encode("ascii")).hexdigest()


def _ancla(orden: str, datos: dict) -> dict | None:
    """Respuesta validada del ancla, None si no hay ancla (sandbox sin inyección). Error → ErrorAncla."""
    proveedor = _proveedor_ancla()
    if proveedor is None:
        return None
    try:
        r = proveedor(orden, datos)
    except ErrorAncla:
        raise
    except Exception as exc:   # cualquier fallo del proveedor cierra, nunca abre
        raise ErrorAncla(f"el ancla de Brida no respondió ({type(exc).__name__})") from exc
    if not isinstance(r, dict) or type(r.get("version")) is not int or r["version"] != VERSION_ANCLA:
        raise ErrorAncla("respuesta del ancla con forma no válida")
    if "error" in r:
        raise ErrorAncla(f"el ancla de Brida rechazó «{orden}»: {str(r['error'])[:80]}")
    if r.get("estado") not in ("sin_alta", "alta") or not RE_HUELLA.fullmatch(str(r.get("huella_activa") or "")):
        raise ErrorAncla("respuesta del ancla con forma no válida")
    if r["estado"] == "alta":
        g_reg, g_led, fecha = r.get("generacion_registro"), r.get("generacion_ledger"), r.get("fecha_maxima")
        ultimo = r.get("ultimo_nonce")
        if not RE_HUELLA.fullmatch(str(r.get("huella_principal") or "")) \
                or type(g_reg) is not int or g_reg < 0 or type(g_led) is not int or g_led < 0 \
                or not RE_HUELLA_LEDGER.fullmatch(str(r.get("huella_ledger") or "")) \
                or type(fecha) not in (int, float) or not math.isfinite(fecha) or fecha < 0 \
                or (ultimo is not None and not RE_NONCE.fullmatch(str(ultimo))):
            raise ErrorAncla("respuesta del ancla con forma no válida")
    return r


def _prueba(firma: dict, mensaje_firmado: bytes, firmante: str) -> dict:
    """La prueba que el auxiliar exige para mutar el ancla: el mensaje exacto que se consume y su firma.

    El auxiliar la verifica con SU clave activa (principal) o, si la firma es de operador, con la clave de operador y
    el aval que esa misma clave activa firmó. El backend no puede fabricarla: no tiene ninguna clave privada.
    """
    prueba = {"mensaje": base64.b64encode(mensaje_firmado).decode("ascii"), "valor": firma.get("valor"),
              "firmante": firmante}
    if firmante == "operador":
        try:
            operador = nucleo._registro_operador()
        except (OSError, ValueError, rutas.SinNvme):
            operador = {}
        aval = operador.get("aval_principal")
        prueba["operador"] = {"clave_publica": operador.get("clave_publica"),
                              "aval": ({k: aval[k] for k in ("fecha", "nonce", "valor", "dominio") if k in aval}
                                       if isinstance(aval, dict) else None)}
    return prueba


def _consumir(datos: dict, firma: dict) -> tuple[dict | None, str | None]:
    """Poda, barrera y nonce sobre un ledger ya válido: (ledger nuevo, None) o (None, motivo)."""
    limite = nucleo._ahora().timestamp() - VIDA_NONCE_S
    usados = {k: v for k, v in datos.items() if k == CLAVE_BARRERA or v >= limite}
    marcas = [(k, v) for k, v in datos.items() if k != CLAVE_BARRERA]
    if marcas:
        usados.setdefault(*max(marcas, key=lambda kv: kv[1]))
    barrera = usados.get(CLAVE_BARRERA)
    if barrera is not None and _momento(firma["fecha"]).timestamp() <= barrera:
        return None, "la firma es anterior a la última reparación del registro de nonces; pide una firma nueva"
    if firma["nonce"] in usados:
        return None, "esa firma ya se usó (nonce repetido)"
    usados[firma["nonce"]] = nucleo._ahora().timestamp()
    return usados, None


def _ledger_en_disco() -> dict | None:
    """El ledger leído y validado, o None si falta o está dañado (ninguno de los dos casos puede coincidir con el ancla)."""
    try:
        if _leer_estado_json(rutas.estado_firmas(NONCES)) is None:
            return None
        return _leer_nonces()
    except (ValueError, OSError):
        return None


def _barrera_anclada(ancla: dict, fecha: str | None = None) -> dict:
    """Ledger de reinicio: barrera ≥ ahora, ≥ la fecha más alta que el ancla vio consumir y ≥ la de la prueba."""
    marcas = [nucleo._ahora().timestamp(), float(ancla.get("fecha_maxima") or 0)]
    if fecha:
        marcas.append(_momento(fecha).timestamp())
    return {CLAVE_BARRERA: max(marcas)}


def _reiniciar_ledger(ancla: dict, prueba: dict, nuevo: dict) -> bool:
    """`reiniciar` del ancla (solo admite {"#barrera": b}) y, solo si avanzó, publicación del ledger."""
    try:
        _ancla("reiniciar", {"prueba": prueba, "generacion_ledger": ancla["generacion_ledger"] + 1,
                             "ledger_nuevo": _canon_ledger(nuevo)})
    except ErrorAncla:
        return False
    _guardar_json_firmas(rutas.estado_firmas(NONCES), nuevo, 0o600)
    return True


def _es_autorrevocacion_sin_aval(prueba: dict) -> bool:
    """Prueba de `gestor-operador-revocar:v1` de un operador sin aval: el auxiliar solo la admite para `avanzar`."""
    if prueba.get("firmante") != "operador" or (prueba.get("operador") or {}).get("aval"):
        return False
    try:
        texto = base64.b64decode(prueba.get("mensaje") or "").decode("utf-8")
    except (ValueError, UnicodeDecodeError):
        return False
    return texto.split("\n", 1)[0] == PREFIJO_OPERADOR_REVOCAR


def _generacion_anclada() -> int | None:
    """La generación del registro anclada, o None sin ancla o sin alta. ErrorAncla si el ancla no responde.

    Sin caché: cada lectura del registro consulta el ancla, así un proceso que viva más que una orden nunca compara
    contra una generación vieja.
    """
    ancla = _ancla("atestar", {})
    return ancla["generacion_registro"] if ancla is not None and ancla["estado"] == "alta" else None


def _anclar_registro(registro: dict) -> None:
    """Antes de publicar un registro: su generación debe ser la anclada o la anclada + 1 (y entonces el ancla avanza
    con la prueba de la firma que acaba de consumirse, una sola vez). ErrorAncla en cualquier otro caso."""
    global _ULTIMA_PRUEBA
    if _proveedor_ancla() is None:
        return
    ancla = _ancla("atestar", {})
    if ancla["estado"] != "alta":
        raise ErrorAncla("Brida aún no ha anclado su clave")
    nueva = registro.get("generacion", 0)
    if nueva == ancla["generacion_registro"]:
        return
    if nueva != ancla["generacion_registro"] + 1 or _ULTIMA_PRUEBA is None:
        raise ErrorAncla("la generación del registro no es la anclada + 1 o no hay una firma consumida que la avale")
    prueba, _ULTIMA_PRUEBA = _ULTIMA_PRUEBA, None
    _ancla("avanzar_registro", {"prueba": prueba, "generacion_registro": nueva})
