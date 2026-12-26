"""Contrato versionado de caso y evidencia del Asistente reparador.

Tipos estrictos (versión 1) para caso, adjunto, evidencia, hallazgo, capacidad del modelo y estado
del caso. Los IDs son opacos y llevan el prefijo de su tipo; los adjuntos guardan metadatos, nunca
contenido crudo ni ruta. La serialización es JSON estable (claves ordenadas, UTF-8) y la validación
es cerrada: clave extra, versión futura, campo obligatorio ausente, valor fuera de lista o límite
excedido son errores tipados (`ErrorCaso.codigo`).

Privacidad, con el único redactor del backend (`privacidad`):
- El texto libre (`resumen`) se **guarda redactado**, en una sola línea y sin caracteres de control; si aun así
  queda una ruta, IP o credencial, se omite entero (`OMITIDO`).
- Los identificadores (`modelo`, `referencia`, `proveedor`) no se reescriben: si llevan ruta,
  usuario, secreto, IP, host local o controles, se **rechazan**.
- El `nombre` de un adjunto rechaza rutas y controles y redacta secretos; es un dato local que
  `saneador_divulgacion` nunca envía.
Validar es idempotente: lo que sale de `validar_*` vuelve a validar sin cambios.

No duplica catálogos: los códigos de hallazgo salen de `asistente_reparacion.CATALOGO`. Las transiciones
de estado no son de este contrato.
"""
from __future__ import annotations

import datetime as _dt
import ipaddress
import json
import re
import secrets
import time
import unicodedata

from . import asistente_reparacion, privacidad

VERSION_CONTRATO = 1

ESTADOS_CASO = ("abierto", "diagnosticando", "plan_propuesto", "aplicado", "revertido", "sin_solucion")
ORIGENES_CASO = ("diagnostico", "adjunto", "pegado", "salud")
TIPOS_ADJUNTO = ("texto", "log", "configuracion", "informe_cierre", "captura", "otro")
FUENTES_EVIDENCIA = ("adjunto", "salud", "diagnostico", "logs", "contexto")
ORIGENES_HALLAZGO = ("catalogo", "adjunto", "modelo")
MODALIDADES = ("texto", "vision", "tools", "estructurada")

LIMITE_NOMBRE = 120
LIMITE_MODELO = 200                # cabe «hf:org/nombre@<commit de 40>»
LIMITE_PROVEEDOR = 60
LIMITE_REFERENCIA = 240
LIMITE_RESUMEN = 400
LIMITE_ADJUNTOS = 20
LIMITE_EVIDENCIAS = 50
LIMITE_HALLAZGOS = 20
LIMITE_CITAS = 20
LIMITE_ENTERO = 2**63 - 1          # cabe en el Int de la app
LIMITE_JSON = 262_144              # caracteres; un caso con todo al máximo queda por debajo
OMITIDO = "<omitido>"              # texto que no se pudo dejar limpio: no se conserva

PREFIJOS = {"caso": "cas", "adjunto": "ad", "evidencia": "ev", "hallazgo": "ha"}
_RE_INSTANTE = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})", re.ASCII)
_RE_REFERENCIA = re.compile(r"[A-Za-z0-9_.:-]+")
_RE_PROVEEDOR = re.compile(r"[A-Za-z0-9][A-Za-z0-9 _.-]*")
_RE_IPV4 = re.compile(r"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])")
_RE_HOST_LOCAL = re.compile(r"\.(?:local|lan|internal|home|corp|arpa|test)(?![\w-])", re.I)   # como privacidad
_RE_REPO = re.compile(r"(?:hf:)?([A-Za-z0-9][\w.-]*)/[\w.-]+(?::[\w.-]+)?", re.ASCII)
_RE_HF_FIJADO = re.compile(r"(hf:[A-Za-z0-9][\w.-]*/[A-Za-z0-9][\w.-]*)(@[0-9a-f]{40})", re.ASCII)   # generar.py
# Los IDs del catálogo van en minúsculas: «skywork…» o «hf-instruct» son palabras, no el prefijo de una clave.
_RE_PREFIJO_DE_PALABRA = re.compile(r"\b(?:sk|hf)(?=[a-z-])")
_RE_TRAMO_DE_CLAVE = re.compile(r"(?=[A-Za-z]*\d)[A-Za-z0-9]{16,}")
# Segunda barrera: si el saneador dejara pasar algo de esto, el resumen se omite entero.
_RE_RESIDUO = re.compile("|".join((
    r"/(?:Users|Volumes)/", _RE_IPV4.pattern, r"(?:AKIA|ASIA)[A-Z0-9]{16}", r"AIza[A-Za-z0-9_-]{30}",
    r"(?:hf|gh[a-z])_[A-Za-z0-9]{16}", r"github_pat_[A-Za-z0-9_]{20}",
    r"sk-(?:[A-Za-z0-9]{1,8}-){0,3}(?=[A-Za-z_]*\d)[A-Za-z0-9_]{16}",
    r"Bearer[ \t]+(?=[A-Za-z]*\d)[A-Za-z0-9._-]{8}")))
_RAICES_RUTA = ("Users", "Volumes", "private", "home", "etc", "var", "tmp")
_BIDI = frozenset(map(chr, (*range(0x202A, 0x202F), *range(0x2066, 0x206A))))


class ErrorCaso(ValueError):
    """Entrada no válida del contrato; el mensaje es propio y nunca repite datos del usuario sin filtrar."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo, self.mensaje = codigo, mensaje


def _invalido(mensaje: str) -> ErrorCaso:
    return ErrorCaso("valor_invalido", mensaje)


def _ahora() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _eco(clave) -> str:
    return re.sub(r"[^A-Za-z0-9._-]", "?", str(clave))[:40] or "?"


def nuevo_id(tipo: str) -> str:
    if tipo not in PREFIJOS:
        raise _invalido("tipo de ID no admitido")
    return f"{PREFIJOS[tipo]}_{secrets.token_hex(8)}"


# ── Texto, redacción e identificadores ──────────────────────────────────────────────────────────

def _es_control(c: str) -> bool:
    """Controles C0/C1, sustitutos sueltos (romperían el UTF-8) y anulaciones bidireccionales."""
    return unicodedata.category(c) in ("Cc", "Cs") or c in _BIDI


def _linea(texto: str) -> str:
    """Una sola línea: los blancos se unifican y el resto de controles se quita."""
    return " ".join("".join(c for c in " ".join(texto.split()) if not _es_control(c)).split())


def _depurar(texto: str, redactor, maximo: int) -> str:
    """Redacta y trunca (en ese orden) hasta que otra pasada no cambie nada; si no converge, omite."""
    texto = _linea(texto)
    for _ in range(4):
        # Una credencial Bearer se guarda con la misma marca que las demás.
        limpio = redactor(texto).replace("Bearer ***", "<credencial>")
        if limpio == unicodedata.normalize("NFKC", texto):
            limpio = texto   # solo habría normalizado: se conserva la tipografía original («…», «N.º»)
        if _RE_RESIDUO.search(limpio):   # antes de truncar: no queda medio dato
            return OMITIDO
        limpio = limpio[:maximo].strip()
        if limpio == texto:
            return texto
        texto = limpio
    return OMITIDO


def _texto(valor, maximo: int) -> str:
    if not isinstance(valor, str) or not valor.strip():
        raise _invalido("texto no vacío esperado")
    texto = valor.strip()
    if len(texto) > maximo:
        raise ErrorCaso("limite_excedido", f"excede {maximo} caracteres")
    return texto


def _redactado(texto: str, redactor, maximo: int) -> str:
    limpio = _depurar(texto, redactor, maximo)
    if not limpio:   # solo controles o invisibles
        raise _invalido("texto no vacío esperado")
    return limpio


def _resumen(valor) -> str:
    return _redactado(_texto(valor, LIMITE_RESUMEN), privacidad.sanear_texto, LIMITE_RESUMEN)


def _nombre(valor) -> str:
    texto = unicodedata.normalize("NFKC", _texto(valor, LIMITE_NOMBRE))
    if any(map(_es_control, texto)) or any(marca in texto for marca in ("/", "\\", "..", "://")):
        raise _invalido("el nombre del adjunto no admite rutas ni caracteres de control")
    return _redactado(texto, privacidad.redactar_secretos, LIMITE_NOMBRE)


def _es_ip(texto: str) -> bool:
    try:
        ipaddress.ip_address(texto.strip("[]"))
    except ValueError:
        return False
    return True


def _identificador(valor, maximo: int, *, palabras: bool = False) -> str:
    """Forma canónica (NFKC) de un identificador. Se rechaza lo privado; nunca se reescribe."""
    canonico = unicodedata.normalize("NFKC", _texto(valor, maximo)).strip()
    if any(_es_control(c) or unicodedata.category(c) == "Cf" for c in canonico):
        raise _invalido("no admite caracteres de control ni invisibles")
    texto = _texto(" ".join(canonico.split()), maximo)
    if texto.startswith(("/", "~")) or any(marca in texto for marca in ("\\", "@", "%", "..", "://")):
        raise _invalido("no admite rutas, usuarios ni URL")
    if _RE_IPV4.search(texto) or "::" in texto or _es_ip(texto) or _RE_HOST_LOCAL.search(texto):
        raise _invalido("no admite direcciones IP ni nombres de equipo")
    probado = texto
    if palabras and not _RE_TRAMO_DE_CLAVE.search(texto):
        probado = _RE_PREFIJO_DE_PALABRA.sub(lambda m: m[0].upper(), texto)
    if privacidad.redactar_secretos(probado) != probado:
        raise _invalido("no admite secretos ni credenciales")
    return texto


def _modelo(valor) -> str:
    fijado = isinstance(valor, str) and _RE_HF_FIJADO.fullmatch(valor.strip())
    valor, revision = (fijado[1], fijado[2]) if fijado else (valor, "")
    texto = _identificador(valor, LIMITE_MODELO - len(revision), palabras=True)
    if "/" in texto:   # solo un repositorio «org/nombre», nunca una ruta
        repo = _RE_REPO.fullmatch(texto)
        if not repo or repo[1] in _RAICES_RUTA:
            raise _invalido("el modelo es un identificador, no una ruta")
    return texto + revision


def _referencia(valor) -> str:
    texto = _identificador(valor, LIMITE_REFERENCIA)
    if not _RE_REFERENCIA.fullmatch(texto):
        raise _invalido("la referencia es opaca: letras, cifras y «_ . : -»")
    return texto


def _proveedor(valor) -> str:
    texto = _identificador(valor, LIMITE_PROVEEDOR)
    if not _RE_PROVEEDOR.fullmatch(texto) or privacidad.redactar_personal(texto) != texto:
        raise _invalido("el proveedor es un alias, nunca una URL ni un equipo")
    return texto


# ── Valores tipados ─────────────────────────────────────────────────────────────────────────────

def _entero(valor) -> int:
    if not isinstance(valor, int) or isinstance(valor, bool) or valor < 0:
        raise _invalido("entero mayor o igual que 0 esperado")
    if valor > LIMITE_ENTERO:
        raise ErrorCaso("limite_excedido", "entero fuera de rango")
    return valor


def _bool(valor) -> bool:
    if not isinstance(valor, bool):
        raise _invalido("booleano esperado")
    return valor


def _enum(opciones):
    def fn(valor):
        if valor not in opciones:
            raise _invalido("valor fuera de la lista cerrada")
        return valor
    return fn


def _id(tipo: str):
    patron = re.compile(PREFIJOS[tipo] + r"_[0-9a-f]{16}")

    def fn(valor):
        if not isinstance(valor, str) or not patron.fullmatch(valor):
            raise ErrorCaso("id_invalido", f"ID opaco de {tipo} esperado ({PREFIJOS[tipo]}_…)")
        return valor
    return fn


def _instante(valor) -> str:
    if isinstance(valor, str) and _RE_INSTANTE.fullmatch(valor):
        try:
            _dt.datetime.fromisoformat(valor)
            return valor
        except ValueError:
            pass
    raise _invalido("instante ISO 8601 con hora y zona esperado")


def _version(valor) -> int:
    if not isinstance(valor, int) or isinstance(valor, bool):
        raise _invalido("versión entera esperada")
    if valor > VERSION_CONTRATO:
        raise ErrorCaso("version_futura", f"contrato posterior a la v{VERSION_CONTRATO}, la vigente")
    if valor != VERSION_CONTRATO:
        raise _invalido("versión no admitida")
    return valor


def _codigo(valor) -> str:
    if not isinstance(valor, str) or (valor not in asistente_reparacion.CATALOGO and valor != "desconocida"):
        raise _invalido("código fuera del catálogo de diagnósticos o «desconocida»")
    return valor


def _plan(valor) -> str:
    if not isinstance(valor, str) or not asistente_reparacion.RE_PLAN.fullmatch(valor):
        raise _invalido("identificador de plan no válido")
    return valor


def _opcional(comprobar):
    return lambda valor: None if valor is None else comprobar(valor)


def _lista(comprobar, maximo: int, etiqueta: str):
    def fn(valor):
        if not isinstance(valor, list):
            raise _invalido("lista esperada")
        if len(valor) > maximo:
            raise ErrorCaso("limite_excedido", f"máximo {maximo} {etiqueta}s")
        salida = []
        for i, item in enumerate(valor):
            try:
                salida.append(comprobar(item))
            except ErrorCaso as e:
                raise ErrorCaso(e.codigo, f"{etiqueta}[{i}]: {e.mensaje}") from None
        if all(isinstance(x, str) for x in salida) and len(set(salida)) != len(salida):
            raise _invalido(f"{etiqueta}s duplicados")
        return salida
    return fn


# ── Tipos del contrato ──────────────────────────────────────────────────────────────────────────

def _validar(datos, tabla: dict, etiqueta: str, opcionales: tuple = ()) -> dict:
    """Valida contra la tabla; una clave de `opcionales` ausente se normaliza a `None`."""
    if not isinstance(datos, dict):
        raise _invalido(f"{etiqueta} debe ser un objeto")
    extra = sorted(_eco(k) for k in datos if k not in tabla)
    if extra:
        raise ErrorCaso("clave_extra", f"{etiqueta}: claves no admitidas: {', '.join(extra)}")
    faltan = sorted(k for k in tabla if k not in datos and k not in opcionales)
    if faltan:
        raise ErrorCaso("campo_faltante", f"{etiqueta}: faltan campos: {', '.join(faltan)}")
    salida = {}
    for clave, comprobar in tabla.items():
        try:
            salida[clave] = comprobar(datos.get(clave))
        except ErrorCaso as e:
            raise ErrorCaso(e.codigo, f"{etiqueta}.{clave}: {e.mensaje}") from None
    return salida


TABLA_ADJUNTO = {"id": _id("adjunto"), "tipo": _enum(TIPOS_ADJUNTO), "nombre": _nombre, "bytes": _entero}
TABLA_EVIDENCIA = {"id": _id("evidencia"), "fuente": _enum(FUENTES_EVIDENCIA), "referencia": _referencia,
                   "resumen": _resumen, "capturado": _instante}
TABLA_HALLAZGO = {"id": _id("hallazgo"), "codigo": _codigo, "origen": _enum(ORIGENES_HALLAZGO),
                  "resumen": _resumen, "evidencias": _lista(_id("evidencia"), LIMITE_CITAS, "evidencia")}
TABLA_CAPACIDAD = {"modelo": _modelo,
                   "modalidades": _lista(_enum(MODALIDADES), len(MODALIDADES), "modalidad"),
                   "contexto": _entero, "local": _bool, "proveedor": _opcional(_proveedor)}


def validar_adjunto(datos) -> dict:
    return _validar(datos, TABLA_ADJUNTO, "adjunto")


def validar_evidencia(datos) -> dict:
    return _validar(datos, TABLA_EVIDENCIA, "evidencia")


def validar_hallazgo(datos) -> dict:
    return _validar(datos, TABLA_HALLAZGO, "hallazgo")


def validar_capacidad(datos) -> dict:
    return _validar(datos, TABLA_CAPACIDAD, "capacidad", ("proveedor",))


TABLA_CASO = {
    "version_contrato": _version, "id": _id("caso"), "estado": _enum(ESTADOS_CASO),
    "creado": _instante, "origen": _enum(ORIGENES_CASO), "modelo": _modelo,
    "adjuntos": _lista(validar_adjunto, LIMITE_ADJUNTOS, "adjunto"),
    "evidencias": _lista(validar_evidencia, LIMITE_EVIDENCIAS, "evidencia"),
    "hallazgos": _lista(validar_hallazgo, LIMITE_HALLAZGOS, "hallazgo"),
    "capacidad": _opcional(validar_capacidad), "actualizado": _opcional(_instante), "plan_id": _opcional(_plan),
}
OPCIONALES_CASO = ("capacidad", "actualizado", "plan_id")


def validar_caso(datos) -> dict:
    # La versión se mira antes que las claves: una v2 existe porque cambia el esquema.
    if isinstance(datos, dict) and "version_contrato" in datos:
        _version(datos["version_contrato"])
    caso = _validar(datos, TABLA_CASO, "caso", OPCIONALES_CASO)
    for etiqueta in ("adjunto", "evidencia", "hallazgo"):
        ids = [fila["id"] for fila in caso[f"{etiqueta}s"]]
        if len(set(ids)) != len(ids):
            raise _invalido(f"hay {etiqueta}s duplicados en el caso")
    ids_evidencia = {e["id"] for e in caso["evidencias"]}
    for h in caso["hallazgos"]:
        for cita in h["evidencias"]:
            if cita not in ids_evidencia:
                raise ErrorCaso("evidencia_inexistente",
                                f"el hallazgo {h['id']} cita la evidencia {cita}, que no está en el caso")
    return caso


def serializar(caso: dict) -> str:
    """JSON estable del caso **normalizado**: claves ordenadas, UTF-8 y separadores compactos."""
    return json.dumps(validar_caso(caso), sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def parsear_caso(texto: str) -> dict:
    if not isinstance(texto, str):
        raise _invalido("se esperaba texto JSON")
    if len(texto) > LIMITE_JSON:
        raise ErrorCaso("limite_excedido", f"el JSON excede {LIMITE_JSON} caracteres")
    try:
        datos = json.loads(texto)
    except (ValueError, RecursionError):
        raise _invalido("el JSON no se pudo leer") from None
    return validar_caso(datos)


# ── Constructores ───────────────────────────────────────────────────────────────────────────────

def nuevo_adjunto(tipo: str, nombre: str, bytes_: int) -> dict:
    return validar_adjunto({"id": nuevo_id("adjunto"), "tipo": tipo, "nombre": nombre, "bytes": bytes_})


def nueva_evidencia(fuente: str, referencia: str, resumen: str, *, capturado: str | None = None) -> dict:
    return validar_evidencia({"id": nuevo_id("evidencia"), "fuente": fuente, "referencia": referencia,
                              "resumen": resumen, "capturado": capturado or _ahora()})


def nuevo_hallazgo(codigo: str, resumen: str, evidencias: list[str], *, origen: str = "catalogo") -> dict:
    return validar_hallazgo({"id": nuevo_id("hallazgo"), "codigo": codigo, "origen": origen,
                             "resumen": resumen, "evidencias": list(evidencias)})


def nueva_capacidad(modelo: str, modalidades: list[str], contexto: int, local: bool, *,
                    proveedor: str | None = None) -> dict:
    return validar_capacidad({"modelo": modelo, "modalidades": list(modalidades), "contexto": contexto,
                              "local": local, "proveedor": proveedor})


def nuevo_caso(origen: str, modelo: str, *, estado: str = "abierto", creado: str | None = None,
               capacidad: dict | None = None) -> dict:
    return validar_caso({"version_contrato": VERSION_CONTRATO, "id": nuevo_id("caso"), "estado": estado,
                         "creado": creado or _ahora(), "origen": origen, "modelo": modelo,
                         "adjuntos": [], "evidencias": [], "hallazgos": [], "capacidad": capacidad})
