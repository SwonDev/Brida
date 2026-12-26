"""Lo que la persona ha guardado de X, para buscarlo por tema, por fecha o por lo que nombra.

`x-guardados consultar --json-stdin`: solo lee el archivo que escribe la app (`rutas.guardados_x`); ni red ni modelo.

Entrada, todo opcional salvo la versión:
  {"version_contrato": 1, "texto": "vídeo", "tema": "video", "tipo": "lora", "coleccion": "…", "dias": 7,
   "desde": "2026-12-17", "hasta": "2026-12-23", "limite": 20}
  - `texto`: todas sus palabras, sin tildes ni mayúsculas y desde el principio de cada una, en lo escrito, el resumen, el tema, los nombres, el autor
    o la colección. El tema se reconoce por su nombre en los tres idiomas: «vídeo» encuentra una publicación en inglés.
  - `dias`, `desde` y `hasta` miran cuándo se guardó, no cuándo se publicó.

Salida: `guardados`, lo último primero, con su enlace, de dónde salió y lo que nombra; `coincidencias` y `total`; y
`pendientes`, los que ningún modelo ha leído todavía y por eso no tienen resumen.

Lo escrito es de otra persona: sale sin caracteres invisibles, recortado y como dato. Nada de aquí da órdenes.
"""
from __future__ import annotations

import datetime as _dt
import json
import os
import re
import unicodedata

from . import novedades, rutas

VERSION_CONTRATO = 1
VERSIONES_ARCHIVO = range(1, 6)
LIMITE, LIMITE_MAXIMO = 20, 100
MAX_TEXTO, MAX_BYTES = 600, 32 * 1024 * 1024
CAMPOS = frozenset({"version_contrato", "texto", "tema", "tipo", "coleccion", "dias", "desde", "hasta", "limite"})
TIPOS = ("modelo", "motor", "lora", "herramienta", "tecnica")
# Los temas de la app (`TemaX.swift`) y cómo se dicen.
TEMAS = {
    "texto": "texto chat text 文本 聊天", "codigo": "código programación code coding 代码 编程",
    "agentes": "agentes agents 智能体", "imagen": "imagen imágenes image images 图像 图片", "video": "vídeo vídeos video videos 视频",
    "voz": "voz sonido audio voice speech sound 语音 声音", "musica": "música canciones music songs 音乐", "3d": "3d 三维",
    "motores": "motores rendimiento engines performance 引擎 性能", "entrenamiento": "entrenamiento training 训练",
    "otros": "otros other 其他"}


class ErrorEntrada(ValueError):
    """La entrada no cumple el contrato. El mensaje es nuestro, nunca el texto recibido."""


def _plano(texto: object) -> str:
    descompuesto = unicodedata.normalize("NFKD", str(texto or "")).casefold()
    return "".join(c for c in descompuesto if not unicodedata.combining(c))


# El chino, el japonés y el coreano no separan las palabras: su principio no se puede reconocer.
SIN_ESPACIOS = "\u1100-\u11ff\u2e80-\u9fff\uac00-\ud7ff\uf900-\ufaff"


def _palabra(palabra: str) -> re.Pattern:
    """La palabra por su principio: «code» encuentra «codex», pero no «decoder»."""
    inicio = "" if re.match(rf"[\W_{SIN_ESPACIOS}]", palabra) else rf"(?<![^\W_{SIN_ESPACIOS}])"
    return re.compile(inicio + re.escape(palabra))


def _dia(valor: object, campo: str) -> _dt.date | None:
    if valor is None:
        return None
    try:
        return _dt.date.fromisoformat(valor) if isinstance(valor, str) and len(valor) == 10 else _falla(campo)
    except ValueError:
        return _falla(campo)


def _falla(campo: str):
    raise ErrorEntrada(f"«{campo}» debe ser una fecha como 2026-12-23")


def validar(entrada: object, hoy: _dt.date) -> dict:
    if not isinstance(entrada, dict) or entrada.get("version_contrato", VERSION_CONTRATO) != VERSION_CONTRATO:
        raise ErrorEntrada("versión de contrato no admitida")
    if set(entrada) - CAMPOS:
        raise ErrorEntrada("la entrada tiene campos desconocidos")
    for campo in ("texto", "coleccion"):
        if entrada.get(campo) is not None and not (isinstance(entrada[campo], str) and len(entrada[campo]) <= 200):
            raise ErrorEntrada(f"«{campo}» debe ser un texto de hasta 200 caracteres")
    for campo, valores in (("tema", tuple(TEMAS)), ("tipo", TIPOS)):
        if entrada.get(campo) is not None and entrada[campo] not in valores:
            raise ErrorEntrada(f"«{campo}» debe ser uno de estos: {', '.join(valores)}")
    for campo, maximo in (("dias", 3650), ("limite", LIMITE_MAXIMO)):
        valor = entrada.get(campo)
        if valor is not None and (isinstance(valor, bool) or not isinstance(valor, int) or not 1 <= valor <= maximo):
            raise ErrorEntrada(f"«{campo}» debe ser un entero de 1 a {maximo}")
    desde, hasta = _dia(entrada.get("desde"), "desde"), _dia(entrada.get("hasta"), "hasta")
    if entrada.get("dias"):
        ultimos = hoy - _dt.timedelta(days=entrada["dias"] - 1)
        desde = max(desde, ultimos) if desde else ultimos
    return {"texto": [_palabra(p) for p in _plano(entrada.get("texto")).split()], "tema": entrada.get("tema"), "tipo": entrada.get("tipo"),
            "coleccion": _plano(entrada.get("coleccion")).strip(), "desde": desde, "hasta": hasta,
            "limite": entrada.get("limite") or LIMITE}


def _leer() -> list[dict]:
    """Los elementos del archivo. Sin archivo no hay nada guardado; uno que no se entiende es un error, no «nada»."""
    ruta = rutas.guardados_x()
    if ruta is None:
        raise ValueError
    try:
        if os.path.getsize(ruta) > MAX_BYTES:
            raise ValueError
        with open(ruta, encoding="utf-8") as archivo:
            datos = json.load(archivo)
    except FileNotFoundError:
        return []
    if not isinstance(datos, dict) or datos.get("version") not in VERSIONES_ARCHIVO:
        raise ValueError
    return [e for e in datos.get("elementos") or [] if isinstance(e, dict)]


def _dict(valor: object) -> dict:
    return valor if isinstance(valor, dict) else {}


def _lista(valor: object) -> list[dict]:
    return [x for x in valor if isinstance(x, dict)] if isinstance(valor, list) else []


def _momento(valor: object) -> _dt.datetime | None:
    if isinstance(valor, bool) or not isinstance(valor, (int, float)):
        return None
    try:
        return _dt.datetime.fromtimestamp(valor).astimezone()
    except (OverflowError, OSError, ValueError):
        return None


def _limpio(texto: object, maximo: int) -> str | None:
    """Una línea visible: lo que escribió otra persona no puede traer caracteres que lo disfracen."""
    linea = " ".join(novedades.sin_controles(str(texto or "")).split())
    return (linea if len(linea) <= maximo else linea[:maximo - 1].rstrip() + "…") or None


def _nombrado(entidad: dict) -> dict:
    enlaces = [u for u in entidad.get("urlsFuente") or [] if isinstance(u, str)]
    prueba = next(iter(_lista(entidad.get("evidencia"))), {})
    return {"tipo": entidad.get("tipo"), "nombre": _limpio(entidad.get("nombre"), 200),
            "enlace": enlaces[0] if enlaces else None, "frase": _limpio(prueba.get("texto"), 300),
            "comprobado": bool(_dict(_dict(entidad.get("investigacion")).get("repositorio")).get("valor"))}


def _fila(elemento: dict) -> tuple[dict, str, _dt.date | None]:
    """(lo que se enseña, todo su texto para buscar, el día en que se guardó)."""
    raiz, marcador, origen = (_dict(elemento.get(c)) for c in ("raiz", "marcador", "procedencia"))
    publicaciones = [raiz, *_lista(elemento.get("respuestas"))]
    guardado, publicado = _momento(origen.get("capturadaEn")), _momento(raiz.get("fecha"))
    tema = marcador.get("tema") if marcador.get("tema") in TEMAS else None
    escrito = "\n".join(str(p.get("texto") or "") for p in publicaciones)
    nombra = [_nombrado(e) for e in _lista(marcador.get("entidades"))]
    fila = {
        "id": elemento.get("id"), "enlace": raiz.get("urlCanonica"), "autor": raiz.get("usuario"),
        "guardado": guardado and guardado.isoformat(timespec="seconds"),
        "publicado": publicado and publicado.isoformat(timespec="seconds"),
        "tema": tema, "coleccion": _limpio(elemento.get("coleccion"), 60), "resumen": _limpio(marcador.get("resumen"), 300),
        "texto": _limpio(escrito, MAX_TEXTO), "nombra": nombra, "mensajes": len(publicaciones),
        "origen": {"botonBrida": "navegador", "hojaCompartir": "compartir"}.get(origen.get("origen")),
        "pendiente": marcador.get("investigacion", "pendiente") in ("pendiente", "en_curso")}
    buscable = [escrito, marcador.get("resumen"), raiz.get("usuario"), elemento.get("coleccion"), TEMAS.get(tema or ""),
                *(f"{n['nombre']} {n['enlace']}" for n in nombra)]
    return fila, _plano("\n".join(str(b) for b in buscable if b)), guardado and guardado.date()


def _coincide(f: dict, fila: dict, buscable: str, dia: _dt.date | None) -> bool:
    if f["tema"] and fila["tema"] != f["tema"]:
        return False
    if f["tipo"] and not any(n["tipo"] == f["tipo"] for n in fila["nombra"]):
        return False
    if f["coleccion"] and _plano(fila["coleccion"]) != f["coleccion"]:
        return False
    if (f["desde"] or f["hasta"]) and dia is None:
        return False
    if f["desde"] and dia < f["desde"] or f["hasta"] and dia > f["hasta"]:
        return False
    return all(palabra.search(buscable) for palabra in f["texto"])


def _respuesta(estado: str = "ok", codigo: str | None = None, mensaje: str | None = None, **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": estado,
            "error": {"codigo": codigo, "mensaje": mensaje} if codigo else None,
            "total": 0, "coincidencias": 0, "pendientes": 0, "guardados": [], **campos}


def consultar(entrada: object, *, hoy: _dt.date | None = None) -> dict:
    try:
        filtro = validar(entrada, hoy or _dt.date.today())
    except ErrorEntrada as e:
        return _respuesta("error", "entrada", str(e))
    try:
        filas = [_fila(e) for e in _leer()]
    except (OSError, ValueError):
        return _respuesta("error", "ilegible", "No se pudo leer lo guardado de X. Abre la sección X de Brida para ver qué pasa.")
    elegidas = [fila for fila, buscable, dia in filas if _coincide(filtro, fila, buscable, dia)]
    elegidas.sort(key=lambda fila: fila["guardado"] or "", reverse=True)
    return _respuesta(total=len(filas), coincidencias=len(elegidas), pendientes=sum(f["pendiente"] for f in elegidas),
                      guardados=elegidas[:filtro["limite"]])


def despachar(argv: list[str], entrada: object) -> dict:
    if argv != ["consultar", "--json-stdin"]:
        return _respuesta("error", "orden", "uso: x-guardados consultar --json-stdin")
    return consultar(entrada)
