"""Destacar, etiquetar y apuntar algo en publicaciones guardadas de X.

`x-guardados anotar --json-stdin`:
  {"version_contrato": 1, "enlaces": ["https://x.com/…/status/1"], "favorita": true, "etiquetas": ["…"], "nota": "…"}
  - Solo cambia lo que viene. `etiquetas` sustituye a las que haya; `[]` y `""` quitan las etiquetas y la nota.
  - O se cambia todo o no se escribe nada: un enlace que no está guardado es un error.

Es el archivo de la app: mismo cerrojo que `AlmacenColeccionesX.swift`, mismas reglas que `MarcadorBridaX.swift` (con un
marcador que no las cumple, la app no lee nada de lo guardado) y se publica con un cambio de nombre. Lo que no se conoce, el
orden y las fechas quedan como estaban.
"""
from __future__ import annotations

import json
import os
import re
import time
import unicodedata

from . import categorias_x, util

MAX_ENLACES, MAX_ENLACE = 50, 500
MAX_ETIQUETAS, MAX_ETIQUETA, MAX_NOTA = 20, 40, 4000
VERSION_ARCHIVO = 7   # la primera que entiende estos campos
CAMPOS = frozenset({"version_contrato", "enlaces", "favorita", "etiquetas", "nota"})
ESPERA_S = 2.0
# Lo que Foundation recorta en los extremos: los espacios de Unicode y el de ancho cero.
_EXTREMOS = re.compile(r"\A[\s\u200b]+|[\s\u200b]+\Z")
_PUBLICACION = re.compile(r"\Ahttps?://(?:www\.|mobile\.)?(?:x|twitter)\.com/[^?#\s]{1,200}/status/(\d{1,25})(?:[/?#]\S*)?\Z")


class ErrorAnotar(ValueError):
    """No se ha cambiado nada. El mensaje es nuestro, nunca el texto recibido."""


class ErrorEntrada(ErrorAnotar):
    """La petición no vale."""


def clave(texto: str) -> str:
    """Dos etiquetas son la misma si solo cambian las mayúsculas, las tildes o los signos."""
    return "".join(c for c in categorias_x._comparable(texto) if c.isalnum())


def etiqueta_limpia(texto: str) -> str:
    return unicodedata.normalize("NFC", categorias_x._linea(texto)).strip("# ")


def _etiquetas(crudas: object) -> list[str]:
    if not isinstance(crudas, list) or len(crudas) > 100 or not all(isinstance(x, str) and len(x) <= 500 for x in crudas):
        raise ErrorEntrada("«etiquetas» es una lista de textos")
    limpias: dict[str, str] = {}
    for texto in map(etiqueta_limpia, crudas):
        if len(texto) > MAX_ETIQUETA:
            raise ErrorEntrada(f"Cada etiqueta puede tener hasta {MAX_ETIQUETA} caracteres.")
        if clave(texto):
            limpias.setdefault(clave(texto), texto)
    if crudas and not limpias:
        raise ErrorEntrada("Las etiquetas necesitan alguna letra o cifra.")
    if len(limpias) > MAX_ETIQUETAS:
        raise ErrorEntrada(f"Una publicación puede tener hasta {MAX_ETIQUETAS} etiquetas.")
    return list(limpias.values())


def _nota(cruda: object) -> str:
    if not isinstance(cruda, str):
        raise ErrorEntrada("«nota» es un texto")
    visible = "".join(c for c in cruda if c in "\n\t" or unicodedata.category(c) not in ("Cc", "Cs"))
    nota = _EXTREMOS.sub("", unicodedata.normalize("NFC", visible))
    if len(nota) > MAX_NOTA:
        raise ErrorEntrada(f"La nota puede tener hasta {MAX_NOTA} caracteres.")
    return nota


def validar(entrada: object) -> tuple[list[str], dict]:
    """(identificadores de las publicaciones, lo que cambia)."""
    if not isinstance(entrada, dict) or entrada.get("version_contrato") != 1 or set(entrada) - CAMPOS:
        raise ErrorEntrada("se esperan enlaces y, al menos, favorita, etiquetas o nota")
    enlaces = entrada.get("enlaces")
    if not isinstance(enlaces, list) or not 1 <= len(enlaces) <= MAX_ENLACES \
            or not all(isinstance(x, str) and len(x) <= MAX_ENLACE for x in enlaces):
        raise ErrorEntrada(f"«enlaces» es una lista de 1 a {MAX_ENLACES} enlaces de publicaciones")
    pedidas = [_PUBLICACION.match(enlace.strip()) for enlace in enlaces]
    if None in pedidas:
        raise ErrorEntrada("Alguno de esos enlaces no es de una publicación guardada.")
    cambios: dict = {}
    if entrada.get("favorita") is not None:
        if not isinstance(entrada["favorita"], bool):
            raise ErrorEntrada("«favorita» debe ser verdadero o falso")
        cambios["favorita"] = entrada["favorita"]
    if entrada.get("etiquetas") is not None:
        cambios["etiquetas"] = _etiquetas(entrada["etiquetas"])
    if entrada.get("nota") is not None:
        cambios["nota"] = _nota(entrada["nota"])
    if not cambios:
        raise ErrorEntrada("se esperan enlaces y, al menos, favorita, etiquetas o nota")
    return list(dict.fromkeys(p[1] for p in pedidas if p)), cambios


def _publicaciones(elemento: dict) -> list[dict]:
    respuestas = elemento.get("respuestas")
    return [p for p in (elemento.get("raiz"), *(respuestas if isinstance(respuestas, list) else ())) if isinstance(p, dict)]


def _como_esta(marcador: dict) -> dict:
    etiquetas = marcador.get("etiquetas")
    return {"favorita": marcador.get("favorita") is True, "etiquetas": etiquetas if isinstance(etiquetas, list) else [],
            "nota": marcador.get("nota") if isinstance(marcador.get("nota"), str) else None}


def _cambiado(marcador: dict | None, cambios: dict, ahora: float) -> dict | None:
    """El marcador con los cambios. Sin marcador, uno como el de una publicación recién llegada, si hay algo que poner."""
    nuevo = dict(marcador) if marcador is not None else {
        "etiquetas": [], "creado": ahora, "actualizado": ahora, "investigacion": "pendiente", "integracion": "no_propuesta",
        "entidades": []}
    sin_nada = dict(nuevo)
    # Los campos que no dicen nada no se escriben: así lo hace la app.
    if "favorita" in cambios:
        nuevo.pop("favorita", None)
        if cambios["favorita"]:
            nuevo["favorita"] = True
    if "etiquetas" in cambios:
        nuevo |= {"etiquetas": cambios["etiquetas"], "etiquetasDePersona": True}
    if "nota" in cambios:
        nuevo.pop("nota", None)
        if cambios["nota"]:
            nuevo["nota"] = cambios["nota"]
    return marcador if marcador is None and nuevo == sin_nada else nuevo


def anotar(archivo: str, entrada: object, *, versiones: range, max_bytes: int, ahora: float | None = None) -> list[dict]:
    """Cada publicación pedida, con lo que tiene ahora y lo que tenía (`antes`), para poder volver atrás."""
    pedidas, cambios = validar(entrada)
    momento = time.time() if ahora is None else ahora
    carpeta = os.path.dirname(archivo)
    if not os.path.isfile(archivo):
        raise ErrorEntrada("Alguno de esos enlaces no es de una publicación guardada.")
    with util.cerrojo(os.path.join(carpeta, ".guardados.lock"), no_seguir=True, plazo_s=ESPERA_S) as turno:
        if not turno.adquirido:
            raise ErrorAnotar("Brida está guardando algo de X ahora mismo. Vuelve a probar.")
        with open(archivo, "rb") as abierto:
            crudo = abierto.read(max_bytes + 1)
        if len(crudo) > max_bytes:
            raise ValueError
        datos = json.loads(crudo.decode("utf-8"))
        if not isinstance(datos, dict) or datos.get("version") not in versiones or not isinstance(datos.get("elementos"), list):
            raise ValueError
        de_quien = {str(p.get("identificador")): i for i, e in reversed(list(enumerate(datos["elementos"]))) if isinstance(e, dict)
                    for p in _publicaciones(e)}
        if any(ident not in de_quien for ident in pedidas):
            raise ErrorEntrada("Alguno de esos enlaces no es de una publicación guardada.")
        salida, cambiadas = [], False
        for indice in dict.fromkeys(de_quien[ident] for ident in pedidas):
            elemento = datos["elementos"][indice]
            previo = elemento.get("marcador")
            if previo is not None and not isinstance(previo, dict):
                raise ValueError
            nuevo = _cambiado(previo, cambios, momento)
            if nuevo != previo:
                elemento["marcador"] = nuevo
                cambiadas = True
            raiz = elemento.get("raiz")
            salida.append({"enlace": raiz.get("urlCanonica") if isinstance(raiz, dict) else None, **_como_esta(nuevo or {}),
                           "cambiada": nuevo != previo, "antes": _como_esta(previo or {})})
        if cambiadas:
            marcadores = [e["marcador"] for e in datos["elementos"] if isinstance(e, dict) and isinstance(e.get("marcador"), dict)]
            if any(m.get("favorita") or m.get("etiquetasDePersona") or m.get("nota") is not None for m in marcadores):
                datos["version"] = VERSION_ARCHIVO
            else:   # un marcador, aunque ya no lleve nada de esto, pide al menos la 2
                datos["version"] = max(2, datos["version"])
            categorias_x.publicar(archivo, datos)
    return salida
