"""Dominio y puntuación del Centro de salud proactivo.

Modelo puro y determinista: no lee reloj, disco, red, registro ni estado. Recibe las comprobaciones ya
observadas y los instantes en texto UTC, y devuelve la instantánea con contrato v1 que consumen
`modelos-vigilante` (revisión ociosa), `salud` (orden CLI) y `diagnostico_exportable` (exportador privado).
`modelos-vigilante` es quien sondea raíces con `almacenamiento_config.estado_ruta`, espacio y servicios, y pasa
los resultados aquí; este módulo no toca rutas.

Puntuación: `100 × suma(peso × factor) / suma(pesos conocidos)`, con factor 1 para `correcto`, 0,5 para `aviso`
y 0 para `critico`. `desconocido` y `no_aplica` quedan fuera del denominador: no aprueban ni suspenden la nota.
`cobertura` es la parte del dominio (100 de peso) con resultado conocido; por eso un `no_aplica` o un
`desconocido` la bajan. Sin peso conocido la puntuación es `null`, nunca 0 ni 100.

La tabla de pesos suma 100 y es la única fuente de los pesos de grupo. Cada comprobación declara su parte; la
suma de un grupo no puede superar su peso. Un `critico` fija el estado global `critico` aunque el promedio sea
alto, y `ordenar` lo coloca primero. Los textos visibles no admiten rutas locales: el Centro muestra alias
funcionales («Biblioteca principal»), no `/Users`, `/Volumes`, `/private`, `/tmp`, `/var` ni `~/`; las sondas
HTTP `/health` y `/slots` sí se aceptan.

Para `asistente_reparacion`, cuando una comprobación es `reparable`, su `causa.codigo` debe coincidir con el
identificador de `asistente_reparacion.DIAGNOSTICOS` o viajar en una evidencia `{"tipo": "diagnostico", "valor":
"<id>"}`; así el contrato v1 no cambia. `modelos-vigilante` reparte el peso del grupo entre comprobaciones y no
asigna los 30 de motores a un opcional desactivado si hay motores requeridos.
"""

# fmt: off
from __future__ import annotations

import datetime as _dt
import re
from collections.abc import Iterable, Mapping, Sequence
from fractions import Fraction
from typing import Any

VERSION_CONTRATO = 1

# Grupos y pesos. Suman 100; no duplicar esta tabla en la app ni en otras unidades.
PESOS: dict[str, int] = {"motores": 30, "almacenamiento": 25, "espacio": 20, "backend": 15, "modelos": 10}
PESO_TOTAL = sum(PESOS.values())

ESTADOS = ("correcto", "aviso", "critico", "desconocido", "no_aplica")
ESTADOS_CONOCIDOS = ("correcto", "aviso", "critico")
FACTORES = {"correcto": Fraction(1), "aviso": Fraction(1, 2), "critico": Fraction(0)}

# Por debajo del 80 % de cobertura el Centro se declara «Comprobación parcial», nunca «Todo bien».
UMBRAL_COBERTURA = Fraction(4, 5)
# Umbrales de espacio, en un solo punto para `modelos-vigilante`.
UMBRAL_ESPACIO_AVISO = Fraction(1, 10)
UMBRAL_ESPACIO_CRITICO = Fraction(1, 20)

_RE_ID = re.compile(r"[a-z0-9][a-z0-9_.:-]{0,63}")
_RE_CODIGO = re.compile(r"[a-z][a-z0-9_]{0,63}")
_RE_TIPO = re.compile(r"[a-z][a-z0-9_]{0,31}")
_RE_INSTANTE = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z")
# Raíz local sensible o de casa. `/health` y `/slots` son sondas HTTP legítimas y no se rechazan.
_RE_RUTA = re.compile(r"(?<![A-Za-z0-9_.-])(?:~[/\\]|/(?:Users|Volumes|private|tmp|var|home|etc|opt|Library|"
                      r"System|Applications|usr|srv|mnt|media|root|run|Network|cores|Developer|dev|bin|sbin)"
                      r"(?![A-Za-z0-9_-]))")
_MAX_ID, _MAX_CODIGO, _MAX_TIPO = 64, 64, 32
_MAX_RESUMEN, _MAX_EVIDENCIA = 200, 160
_CAMPOS = frozenset({"id", "categoria", "estado", "peso", "causa", "evidencias", "reparable"})
_REQUERIDOS = frozenset({"id", "categoria", "estado", "peso"})
_ORDEN_ESTADO = {"critico": 0, "aviso": 1, "desconocido": 2, "no_aplica": 3, "correcto": 4}


class ErrorCentroSalud(ValueError):
    """Entrada inválida del dominio; `codigo` es estable para el contrato de
    `salud`."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo, self.mensaje = codigo, mensaje


def _texto(valor: Any, campo: str, *, maximo: int) -> str:
    if not isinstance(valor, str):
        raise ErrorCentroSalud(campo, f"{campo}: se esperaba texto")
    limpio = valor.strip()
    if not limpio or len(limpio) > maximo:
        raise ErrorCentroSalud(campo, f"{campo}: vacío o de más de {maximo} caracteres")
    if any(ord(c) < 32 for c in limpio) or _RE_RUTA.search(limpio):
        raise ErrorCentroSalud(campo, f"{campo}: control o ruta local no admitidos")
    return limpio


def _causa(valor: Any, estado: str) -> dict[str, str] | None:
    if valor is None:
        if estado in ("aviso", "critico", "desconocido"):
            raise ErrorCentroSalud("causa", f"{estado}: exige causa {{codigo, resumen}}")
        return None
    if estado == "correcto":
        raise ErrorCentroSalud("causa", "correcto: no lleva causa")
    if not isinstance(valor, Mapping) or set(valor) != {"codigo", "resumen"}:
        raise ErrorCentroSalud("causa", "causa: exige exactamente {codigo, resumen}")
    codigo = _texto(valor["codigo"], "codigo", maximo=_MAX_CODIGO)
    if not _RE_CODIGO.fullmatch(codigo):
        raise ErrorCentroSalud("codigo", "codigo: solo minúsculas, cifras y guion bajo")
    return {"codigo": codigo, "resumen": _texto(valor["resumen"], "resumen", maximo=_MAX_RESUMEN)}


def _evidencias(valor: Any) -> list[dict[str, str]]:
    if not isinstance(valor, (list, tuple)):
        raise ErrorCentroSalud("evidencias", "evidencias: se esperaba una lista")
    salida = []
    for evidencia in valor:
        if not isinstance(evidencia, Mapping) or set(evidencia) != {"tipo", "valor"}:
            raise ErrorCentroSalud("evidencias", "cada evidencia exige exactamente {tipo, valor}")
        tipo = _texto(evidencia["tipo"], "tipo", maximo=_MAX_TIPO)
        if not _RE_TIPO.fullmatch(tipo):
            raise ErrorCentroSalud("tipo", "tipo: solo minúsculas, cifras y guion bajo")
        salida.append({"tipo": tipo, "valor": _texto(evidencia["valor"], "valor", maximo=_MAX_EVIDENCIA)})
    return salida


def _validar_comprobacion(bruta: Any) -> dict[str, Any]:
    if not isinstance(bruta, Mapping):
        raise ErrorCentroSalud("comprobacion", "cada comprobación tiene que ser un objeto")
    faltan, sobran = _REQUERIDOS - set(bruta), set(bruta) - _CAMPOS
    if faltan or sobran:
        raise ErrorCentroSalud("campo", f"faltan {sorted(faltan)}, sobran {sorted(sobran)}")
    ident = _texto(bruta["id"], "id", maximo=_MAX_ID)
    if not _RE_ID.fullmatch(ident):
        raise ErrorCentroSalud("id", "id: solo minúsculas, cifras y ._:- (máximo 64)")
    categoria, estado, peso = bruta["categoria"], bruta["estado"], bruta["peso"]
    if categoria not in PESOS:
        raise ErrorCentroSalud("categoria", f"categoria: una de {sorted(PESOS)}")
    if estado not in ESTADOS:
        raise ErrorCentroSalud("estado", f"estado: uno de {list(ESTADOS)}")
    if isinstance(peso, bool) or not isinstance(peso, int) or not 1 <= peso <= PESOS[categoria]:
        raise ErrorCentroSalud("peso", f"peso: entero entre 1 y {PESOS[categoria]} para {categoria}")
    reparable = bruta.get("reparable", False)
    if not isinstance(reparable, bool):
        raise ErrorCentroSalud("reparable", "reparable: se esperaba booleano")
    if reparable and estado in ("correcto", "no_aplica"):
        raise ErrorCentroSalud("reparable", f"{estado}: no puede ser reparable")
    return {"id": ident, "categoria": categoria, "estado": estado, "peso": peso,
            "causa": _causa(bruta.get("causa"), estado),
            "evidencias": _evidencias(bruta.get("evidencias", ())), "reparable": reparable}


def validar(comprobaciones: Iterable[Mapping[str, Any]]) -> list[dict[str, Any]]:
    """Normaliza y valida un iterable; rechaza ids duplicados y grupos por encima de su peso."""
    if isinstance(comprobaciones, (str, bytes, bytearray, Mapping)) or not isinstance(comprobaciones, Iterable):
        raise ErrorCentroSalud("comprobaciones", "comprobaciones: se esperaba un iterable de objetos")
    salida, vistos, por_grupo = [], set(), dict.fromkeys(PESOS, 0)
    for bruta in comprobaciones:
        comprobacion = _validar_comprobacion(bruta)
        if comprobacion["id"] in vistos:
            raise ErrorCentroSalud("id", f"id duplicado: {comprobacion['id']}")
        vistos.add(comprobacion["id"])
        grupo = comprobacion["categoria"]
        por_grupo[grupo] += comprobacion["peso"]
        if por_grupo[grupo] > PESOS[grupo]:
            raise ErrorCentroSalud("peso", f"peso: el grupo {grupo} supera {PESOS[grupo]}")
        salida.append(comprobacion)
    return salida


def comprobacion(*, id: str, categoria: str, estado: str, peso: int, causa: Mapping[str, str] | None = None,
                 evidencias: Sequence[Mapping[str, str]] = (), reparable: bool = False) -> dict[str, Any]:
    """Construye una comprobación validada, cómoda para `modelos-vigilante` y para las
    pruebas focalizadas."""
    return _validar_comprobacion({"id": id, "categoria": categoria, "estado": estado, "peso": peso,
                                  "causa": causa, "evidencias": list(evidencias), "reparable": reparable})


def _metricas(lista: list[dict[str, Any]]) -> dict[str, Any]:
    conocido = sum(c["peso"] for c in lista if c["estado"] in ESTADOS_CONOCIDOS)
    acumulado = sum(Fraction(c["peso"]) * FACTORES[c["estado"]] for c in lista if c["estado"] in ESTADOS_CONOCIDOS)
    # Mitad hacia arriba sobre una fracción exacta: no depende de cómo represente el binario un .5.
    puntuacion = None if conocido == 0 else int(acumulado * 100 / conocido + Fraction(1, 2))
    cobertura = Fraction(conocido, PESO_TOTAL)
    recuento = {estado: sum(1 for c in lista if c["estado"] == estado) for estado in ESTADOS}
    estado = ("critico" if recuento["critico"] else "aviso" if recuento["aviso"] else
              "parcial" if recuento["desconocido"] or puntuacion is None or cobertura < UMBRAL_COBERTURA else "ok")
    return {"puntuacion": puntuacion, "cobertura": round(float(cobertura), 4), "estado": estado, "recuento": recuento}


def estado_espacio(libre_bytes: int, total_bytes: int, requisito_bytes: int = 0) -> str:
    """Estado de un volumen: crítico si no cubre el requisito o queda <5 % libre; aviso <10 %."""
    if any(isinstance(v, bool) or not isinstance(v, int) for v in (libre_bytes, total_bytes, requisito_bytes)) \
            or total_bytes <= 0 or libre_bytes < 0 or requisito_bytes < 0:
        raise ErrorCentroSalud("espacio", "se esperaban enteros no negativos y total > 0")
    if libre_bytes < requisito_bytes:
        return "critico"
    proporcion = Fraction(libre_bytes, total_bytes)
    return "critico" if proporcion < UMBRAL_ESPACIO_CRITICO else \
        "aviso" if proporcion < UMBRAL_ESPACIO_AVISO else "correcto"


def puntuar(comprobaciones: Iterable[Mapping[str, Any]]) -> dict[str, Any]:
    """Puntaje puro: `puntuacion`, `cobertura`, estado global y recuento por estado. No muta la entrada."""
    return _metricas(validar(comprobaciones))


def _ordenar(lista: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    return sorted(lista, key=lambda c: (_ORDEN_ESTADO[c["estado"]], c["id"]))


def ordenar(comprobaciones: Iterable[Mapping[str, Any]]) -> list[dict[str, Any]]:
    """Copia ordenada para presentar: crítico, aviso, desconocido, no_aplica y correcto; empate por id."""
    return _ordenar(validar(comprobaciones))


def _instante(valor: Any, campo: str) -> _dt.datetime:
    if not isinstance(valor, str) or not _RE_INSTANTE.fullmatch(valor):
        raise ErrorCentroSalud(campo, f"{campo}: instante UTC con formato AAAA-MM-DDTHH:MM:SSZ")
    try:
        return _dt.datetime.strptime(valor, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError as error:
        raise ErrorCentroSalud(campo, f"{campo}: fecha inválida ({error})") from None


def instantanea(comprobaciones: Iterable[Mapping[str, Any]], *, capturado: str,
                proxima_comprobacion: str) -> dict[str, Any]:
    """Respuesta de salud v1 completa. El reloj lo pone quien llama: aquí no se lee la hora del sistema."""
    momento = _instante(capturado, "capturado")
    proxima = _instante(proxima_comprobacion, "proxima_comprobacion")
    if proxima <= momento:
        raise ErrorCentroSalud("proxima_comprobacion", "proxima_comprobacion: tiene que ser posterior a capturado")
    lista = validar(comprobaciones)
    resultado = _metricas(lista)
    return {"version_contrato": VERSION_CONTRATO, "estado": resultado["estado"], "error": None,
            "capturado": capturado, "proxima_comprobacion": proxima_comprobacion,
            "puntuacion": resultado["puntuacion"], "cobertura": resultado["cobertura"],
            "comprobaciones": _ordenar(lista)}
# fmt: on
