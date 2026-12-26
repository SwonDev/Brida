"""Exportador privado del diagnóstico del Centro de salud.

Proyecta la instantánea sobre una lista positiva de tipos cerrados (enumeraciones, números finitos, booleanos, fechas
ISO, códigos del catálogo `CODIGOS` y plantillas propias): ningún texto libre del entorno se copia. `serializar` aplica
los detectores de `privacidad.py` (único dueño) a cada cadena decodificada y al documento final, y falla cerrado.
`centro_salud` aporta instantánea y pesos. No escribe ni abre red.
"""

from __future__ import annotations

import functools
import json
import math
import pathlib
import platform
import re
import time
from collections.abc import Mapping

from .privacidad import detectar_datos_privados

VERSION_CONTRATO, TIPO_INFORME = 1, "diagnostico_salud"
MAX_COMPROBACIONES, MAX_EVIDENCIAS, MAX_OMITIDOS, MAX_BYTES = 120, 4, 60, 65536
ESTADOS = ("correcto", "aviso", "critico", "desconocido", "no_aplica")
ESTADOS_GLOBALES = ("ok", "parcial", "aviso", "critico")  # los de `centro_salud._metricas`
_ORDEN = {"critico": 0, "aviso": 1, "desconocido": 2, "no_aplica": 3, "correcto": 4}  # = `_ORDEN_ESTADO`
TIPOS_EVIDENCIA = ("raiz", "espacio", "volumen", "motor", "modelo", "servicio", "contrato", "diagnostico", "otro")
CAPACIDADES = tuple(("volumen_red runtimes_en_red motores_instalados modelos_registrados backend_contrato "
                     "vigilante_version").split())
ALIAS = dict(raiz="almacenamiento", espacio="volumen", volumen="volumen", motor="runtime", modelo="modelo",
             servicio="servicio", contrato="contrato", diagnostico="diagnostico", otro="elemento")
CAUSA_GENERICA = "El Centro de salud informa de una causa."
PLANTILLAS_CAUSA = {"volumen_inaccesible": "El almacenamiento no responde.",
                    "espacio_critico": "El espacio libre no cubre la próxima operación.",
                    "backend_caido": "El servicio local no respondió a la última comprobación.",
                    "contrato_incompatible": "La versión del contrato no es la esperada."}
# Catálogo cerrado de códigos. `centro_salud` solo valida la forma; las causas las emite la revisión ociosa
# de `modelos-vigilante` (`_checks_*`) a través de `centro_salud.comprobacion`. Se suman los diagnósticos
# reparables de `asistente_reparacion.DIAGNOSTICOS` y las plantillas propias. Lo demás sale como `otro`.
CAUSAS_B1 = ("revision_aplazada volumen_sin_respuesta volumen_sin_verificar volumen_no_conectado "
             "sin_almacenamiento espacio_sin_medir espacio_critico espacio_bajo sin_motores motor_colgado "
             "modelo_incompatible motor_ausente motor_reinstalando servicio_cerrado sin_modelos modelo_sin_verificar modelo_ausente "
             "catalogo_vacio vigilante_atrasado deteccion_distinta").split()
DIAGNOSTICOS = ("descarga_fallida descarga_atascada motor_caido motor_colgado mcode_parado generacion_memoria "
                "voz_caida haru_caido nvme_no_montado cache_corrupta permisos modelo_incompatible modelo_corrupto "
                "dependencia_faltante puerto_ocupado endpoint_equivocado acceso_por_renovar").split()
CODIGOS = frozenset(CAUSAS_B1) | frozenset(DIAGNOSTICOS) | frozenset(PLANTILLAS_CAUSA)
_PREFIJOS = "motores almacenamiento espacio servicio modelos contrato backend vigilante raiz modelo datos"
_ROLES = ("modelos datos biblioteca raiz servicio vigilante backend contrato integridad motores almacenamiento "
          "espacio modelo volumen runtime descargas cache principal revision troncal sin_configurar "
          "sin_verificar raices sin_medir volumenes configurados catalogo")
RE_ID = re.compile(rf"(?:{'|'.join(_PREFIJOS.split())}):(?:{'|'.join(_ROLES.split())})(?:-[0-9]{{1,3}})?", re.A)
RE_VERSION = re.compile(r"[0-9]{1,4}\.[0-9]{1,4}(?:\.[0-9]{1,6})?", re.A)
RE_ISO = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", re.A)


class ErrorExportacion(ValueError):
    """Entrada no exportable o fuga detectada. `codigo` es nuestro; `mensaje` nunca repite datos."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo


detectar = detectar_datos_privados  # True si el texto contiene un patrón que el informe no debe contener


def _b1():
    """El módulo de `centro_salud`, o `ErrorExportacion` si falta (nunca un `ImportError` crudo)."""
    try:
        from . import centro_salud  # noqa: PLC0415 — B1 puede no estar fusionado aún
    except ImportError:
        raise ErrorExportacion("contrato_no_disponible", "el Centro de salud no está instalado") from None
    return centro_salud


@functools.cache
def _motores_conocidos():
    """IDs del catálogo de motores (`motores.json`); sin catálogo legible no se conserva ninguno."""
    try:
        return frozenset(k for k in json.loads(pathlib.Path(__file__).with_name("motores.json").read_bytes())
                         if not k.startswith("_"))
    except (OSError, ValueError, AttributeError, TypeError):
        return frozenset()


def _numero(valor, minimo, maximo, *, entero=False):
    """(número validado, None) o (None, razón). Rechaza bool, NaN, infinitos y fuera de rango."""
    if isinstance(valor, bool) or not isinstance(valor, (int, float)):
        return None, "tipo_invalido"
    if isinstance(valor, float) and not math.isfinite(valor):
        return None, "no_finito"
    if not minimo <= valor <= maximo:
        return None, "fuera_de_rango"
    return (int(valor) if entero else valor if isinstance(valor, int) else round(valor, 3)), None


def _enum(valor, opciones, defecto, campo, avisar):
    """El valor si está en la lista cerrada; si no, el valor por defecto y un aviso (nunca el valor recibido)."""
    if valor in opciones:
        return valor
    avisar(campo, "fuera_de_lista")
    return defecto


def _iso(valor):
    return valor if isinstance(valor, str) and RE_ISO.fullmatch(valor) else None


def _id(crudo, categoria, ctx):
    """Conserva un ID de vocabulario cerrado o `motores:<motor conocido>`; lo demás pasa a alias ordinal."""
    limpio = crudo.strip().lower() if isinstance(crudo, str) else ""
    motor = limpio.startswith("motores:") and limpio[8:] in _motores_conocidos()
    if (RE_ID.fullmatch(limpio) or motor) and not detectar(limpio):
        return limpio
    clave = ("id", categoria)
    ctx["contadores"][clave] = ctx["contadores"].get(clave, 0) + 1
    ctx["avisar"]("id", "alias_ordinal")
    return f"{categoria}:elemento-{ctx['contadores'][clave]}"


def _causa(causa, avisar, campo):
    """Código del catálogo → plantilla propia; fuera de catálogo → `otro`. Nunca se copia el resumen."""
    if not isinstance(causa, Mapping):
        avisar(campo, "tipo_invalido")
        return None
    if isinstance(codigo := causa.get("codigo"), str) and codigo in CODIGOS:  # isinstance: una lista no es hashable
        return {"codigo": codigo, "resumen": PLANTILLAS_CAUSA.get(codigo, CAUSA_GENERICA)}
    avisar(campo, "fuera_de_lista")
    return {"codigo": "otro", "resumen": CAUSA_GENERICA if campo == "causa" else "Fallo no clasificado del servicio local."}


def _evidencia(item, ctx):
    if not isinstance(item, Mapping):
        ctx["avisar"]("evidencias", "tipo_invalido")
        return None
    tipo = _enum(item.get("tipo"), TIPOS_EVIDENCIA, "otro", "tipo", ctx["avisar"])
    salida = {"tipo": tipo}
    if isinstance(item.get("red"), bool):
        salida["red"] = item["red"]
    elif item.get("red") is not None:
        ctx["avisar"]("red", "tipo_invalido")
    if tipo == "diagnostico" and item.get("valor") in DIAGNOSTICOS:
        salida["valor"] = item["valor"]  # identificador del asistente (contrato de
                                         # `centro_salud` para `asistente_reparacion`)
    else:
        base = ("runtime-remoto" if salida.get("red") else "runtime-local") if tipo == "motor" else ALIAS[tipo]
        ctx["contadores"][base] = ctx["contadores"].get(base, 0) + 1
        salida["valor"] = f"{base}-{ctx['contadores'][base]}"
        if "valor" in item:
            ctx["avisar"]("valor", "alias_ordinal")  # el texto de entrada nunca se copia
    for campo in ("libre_gib", "total_gib"):
        numero, razon = _numero(item.get(campo), 0, 1e6)
        if numero is None and item.get(campo) is not None:
            ctx["avisar"](campo, razon)
        elif numero is not None:
            salida[campo] = numero if isinstance(numero, int) else round(numero, 1)
    if (caduca := _iso(item.get("caduca"))) is not None:
        salida["caduca"] = caduca
    elif item.get("caduca") is not None:
        ctx["avisar"]("caduca", "fuera_de_lista")
    return salida


def _comprobacion(item, ctx):
    if not isinstance(item, Mapping):
        ctx["avisar"]("comprobaciones", "tipo_invalido")
        return None
    estado = _enum(item.get("estado"), ESTADOS, "desconocido", "estado", ctx["avisar"])
    categoria = _enum(item.get("categoria"), ctx["categorias"], "otro", "categoria", ctx["avisar"])
    salida = {"id": _id(item.get("id"), categoria, ctx), "categoria": categoria, "estado": estado}
    numero, razon = _numero(item.get("peso"), 0, 100)
    if numero is not None:
        salida["peso"] = numero  # entero si llega entero, como lo define
                                 # `centro_salud`
    elif item.get("peso") is not None:
        ctx["avisar"]("peso", razon)
    if item.get("causa") is not None and (causa := _causa(item["causa"], ctx["avisar"], "causa")):
        salida["causa"] = causa
    if isinstance(item.get("reparable"), bool):
        salida["reparable"] = item["reparable"]
    elif item.get("reparable") is not None:
        ctx["avisar"]("reparable", "tipo_invalido")
    crudas = item.get("evidencias")
    if isinstance(crudas, list):
        if len(crudas) > MAX_EVIDENCIAS:
            ctx["truncado"] = True
            ctx["avisar"]("evidencias", "limite_de_entradas")
        salida["evidencias"] = [e for e in (_evidencia(x, ctx) for x in crudas[:MAX_EVIDENCIAS]) if e]
    elif crudas is not None:
        ctx["avisar"]("evidencias", "tipo_invalido")
    return salida


def _resumen(datos, avisar):
    salida = {"estado": _enum(datos.get("estado"), ESTADOS_GLOBALES, "parcial", "estado", avisar)}  # nunca «ok»
    for campo, maximo, entero in (("puntuacion", 100, True), ("cobertura", 1, False)):
        numero, razon = _numero(datos.get(campo), 0, maximo, entero=entero)
        if numero is not None or campo == "puntuacion":
            salida[campo] = numero
        if numero is None and datos.get(campo) is not None:
            avisar(campo, razon)
    for campo in ("capturado", "proxima_comprobacion"):
        if (valor := _iso(datos.get(campo))) is not None:
            salida[campo] = valor
        elif datos.get(campo) is not None:
            avisar(campo, "fuera_de_lista")
    return salida


def _capacidades(entrada, avisar):
    if not isinstance(entrada, Mapping):
        if entrada is not None:
            avisar("capacidades", "tipo_invalido")
        return {}
    salida = {}
    for clave, valor in entrada.items():
        if clave not in CAPACIDADES:
            avisar("capacidades", "clave_desconocida")
            continue
        version = clave == "vigilante_version" and isinstance(valor, str) and RE_VERSION.fullmatch(valor)
        if not (version or isinstance(valor, bool)):
            valor, razon = _numero(valor, 0, 1e6)  # sin cifras largas: una de 9-10 se leería como IP
            if valor is None:
                avisar(clave, razon)
        if valor is not None:
            salida[clave] = valor
    return salida


def _errores(instantanea, avisar):
    salida, error = [], instantanea.get("error")
    if error is not None and (causa := _causa(error, avisar, "error")):
        salida.append({"codigo": causa["codigo"], "mensaje": causa["resumen"]})
    if instantanea.get("version_contrato") != VERSION_CONTRATO:
        salida.append({"codigo": "contrato_incompatible", "mensaje": PLANTILLAS_CAUSA["contrato_incompatible"]})
    return salida


def construir(instantanea, *, version_aplicacion=None, capacidades=None, generado=None):
    """Proyecta la instantánea sobre la lista positiva. Determinista para la misma entrada."""
    if not isinstance(instantanea, Mapping):
        raise ErrorExportacion("instantanea_invalida", "la instantánea de salud no es un objeto")
    omitidos = []

    def avisar(campo, razon):
        _anotar(omitidos, campo, razon)

    pesos = dict(_b1().PESOS)  # tabla de pesos y categorías de `centro_salud`; no se duplica
                               # aquí
    ctx = {"avisar": avisar, "contadores": {}, "truncado": False, "categorias": tuple(pesos)}
    crudas = instantanea.get("comprobaciones")
    if crudas is not None and not isinstance(crudas, list):
        avisar("comprobaciones", "tipo_invalido")
    comprobaciones = [c for x in (crudas if isinstance(crudas, list) else []) if (c := _comprobacion(x, ctx))]
    comprobaciones.sort(key=lambda c: (_ORDEN.get(c["estado"], 9), c["id"]))
    if len(comprobaciones) > MAX_COMPROBACIONES:
        comprobaciones = comprobaciones[:MAX_COMPROBACIONES]
        ctx["truncado"] = True
        avisar("comprobaciones", "limite_de_entradas")
    sistema, maquina = platform.mac_ver()[0].strip(), platform.machine().strip()
    aplicacion = {"sistema": f"macOS {sistema if RE_VERSION.fullmatch(sistema) else 'desconocido'}",
                  "arquitectura": maquina if maquina in ("arm64", "x86_64", "aarch64", "i386") else "desconocida"}
    if version_aplicacion is not None:
        if isinstance(version_aplicacion, str) and RE_VERSION.fullmatch(version_aplicacion):
            aplicacion["version"] = version_aplicacion
        else:
            avisar("version", "texto_no_exportable")
    momento = _iso(generado)
    if generado is not None and momento is None:
        avisar("generado", "fuera_de_lista")
    return {
        "version_contrato": VERSION_CONTRATO, "tipo": TIPO_INFORME, "error": None,
        "generado": momento or time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "aplicacion": aplicacion, "resumen": _resumen(instantanea, avisar), "pesos": pesos,
        "comprobaciones": comprobaciones, "errores": _errores(instantanea, avisar),
        "capacidades": _capacidades(capacidades if capacidades is not None else instantanea.get("capacidades"), avisar),
        "truncado": bool(ctx["truncado"]), "omitidos": omitidos,
    }


def _anotar(lista, campo, razon):
    entrada = {"campo": campo, "razon": razon}
    if entrada not in lista and len(lista) < MAX_OMITIDOS:
        lista.append(entrada)
    elif entrada not in lista:
        lista[-1] = {"campo": "omitidos", "razon": "limite_de_avisos"}


def _cadenas(valor):
    """Todas las cadenas de un valor ya validado como JSON, claves incluidas."""
    if isinstance(valor, Mapping):
        return [c for clave, hijo in valor.items() for c in (str(clave), *_cadenas(hijo))]
    if isinstance(valor, (list, tuple)):
        return [c for hijo in valor for c in _cadenas(hijo)]
    return [valor] if isinstance(valor, str) else []


def serializar(informe):
    """JSON UTF-8 estricto, acotado a `MAX_BYTES`. Falla cerrado si una cadena decodificada (tras normalizar:
    NFKC, sin invisibles, espacios unidos) o el texto final contienen un patrón prohibido, o si no cabe."""
    if not isinstance(informe, Mapping):
        raise ErrorExportacion("informe_invalido", "el informe no es un objeto")
    try:
        json.dumps(informe, allow_nan=False)  # NaN, infinitos, objetos ajenos o anidamiento sin fin
        cadenas = _cadenas(informe)
    except (TypeError, ValueError, RecursionError):
        raise ErrorExportacion("informe_invalido", "el informe no es JSON estricto") from None
    if any(detectar(cadena) for cadena in cadenas):
        raise ErrorExportacion("fuga_detectada", "el informe contenía un patrón prohibido")
    datos = dict(informe, comprobaciones=list(informe.get("comprobaciones") or []),
                 omitidos=list(informe.get("omitidos") or []))
    while True:
        texto = json.dumps(datos, ensure_ascii=False, indent=1, allow_nan=False) + "\n"
        if len(texto.encode("utf-8")) <= MAX_BYTES:
            break
        if not (datos["comprobaciones"] or datos["omitidos"]):
            raise ErrorExportacion("informe_demasiado_grande", "el informe supera el tamaño máximo")
        datos["truncado"] = True  # se recortan elementos enteros, nunca cadenas
        if datos["comprobaciones"]:
            datos["comprobaciones"].pop()
            _anotar(datos["omitidos"], "comprobaciones", "limite_de_bytes")
        else:
            datos["omitidos"].pop()
    if detectar(texto):
        raise ErrorExportacion("fuga_detectada", "el informe contenía un patrón prohibido")
    return texto


def leer_instantanea(comprobaciones, *, capturado, proxima_comprobacion):
    """Costura con la firma real de `centro_salud.instantanea`; el mensaje de `centro_salud` no se repite (puede
    citar un id)."""
    centro = _b1()
    try:
        return centro.instantanea(comprobaciones, capturado=capturado, proxima_comprobacion=proxima_comprobacion)
    except ValueError:  # `ErrorCentroSalud` hereda de ValueError
        raise ErrorExportacion("instantanea_invalida", "el Centro de salud rechazó la instantánea") from None


def exportar(instantanea, **opciones):
    """Informe saneado listo para stdout o para que la app lo guarde."""
    return serializar(construir(instantanea, **opciones))
