"""Búsqueda semántica local con el servicio EmbeddingGemma existente.

Entrada JSON por stdin (≤ 16 KiB): {consulta ≤ 500 caracteres, ambitos ⊆ lista cerrada,
limite 1-50}. La salida es {version_contrato, error, modo «semantico»|«texto», aviso, resultados,
facetas, avisos}. Los avisos traen los términos de dominio no reconocidos («no reconocido: …»)
y licencias no reconocidas, ya que ignoren el texto libre.
El índice vive en rutas.estado("busqueda/") (carpeta 0700, index.json 0600), se actualiza por
hash del texto (incremental, bajo demanda, sin sondear) y nunca toca cuentas, credenciales,
el Llavero, tokens ni registros con cabeceras. Solo se indexa lo que ya está en disco; no se
piden fichas ni model cards nuevas ni se toca HF/Civitai. Si el servicio no responde (o la URL
no es loopback), se hace búsqueda literal con aviso; el servicio no se arranca ni se para.

Facetas: la consulta en lenguaje natural se traduce a facetas estructuradas («MoE de Qwen en MLX que quepa»
→ {moe: true, fabricante: "qwen", formato: "mlx", cabe: true}) y los documentos se filtran por ellas antes
de puntuar; la entrada admite también `filtros` explícitos (misma forma, aditiva; ausente = sin filtros).
Los datos estructurados normalizados por modelo viven en `modelo_metadatos.py`; la tabla de fabricantes en
`fabricantes.py` (la misma que usa la app para los logos). La salida añade «facetas» (etiquetas en español
de las facetas activas) y «facetas» por resultado (datos estructurados del documento), plus «avisos» con los
términos de dominio no reconocidos en la consulta natural.

El ámbito «guardados_x» delega en `guardados_x.consultar`, que lee lo guardado de X y tiene su propio índice
(`guardados_x_indice`): son miles de publicaciones y no caben en el plazo ni en el tope de este.

El ámbito «inventario» es específico: documenta SOLO datos locales ya existentes (catálogo,
motores.json, versiones.json, medidas.jsonl y estado real de runtimes) — sin red y sin lecturas
del Llavero ni de cuentas. Cubre un documento por modelo (estado mostrado, motores y bloqueos,
contexto/opciones, visión, niveles de razonamiento, tok/s, benchmark y prefill resumido,
pesos, formato y notas) y uno por motor (nombre, gestión, experimental, bloqueo, versión y nota).
"""

from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import math
import os
import re
import stat
import sys
import threading
import time
import urllib.request
import uuid
from urllib.parse import urlsplit

from . import cantidades, consultas_facetas, fabricantes, modelo_metadatos, rutas, util

VERSION_CONTRATO = 1
MAX_STDIN = 16 * 1024
MAX_CONSULTA = 500
MAX_RESULTADOS_CAP = 50
MAX_DOCUMENTOS_POR_AMBITO = {
    "catalogo": 100,
    "recomendaciones": 100,
    "detectados": 100,
    "descargas": 100,
    "fichas": 100,
    "actividad": 100,
    "inventario": 300,
    "conversaciones": 1500,
    "artefactos": 50,
}
MAX_CHARS_DOC = 2000
MAX_CHARS_FRAGMENTO = 400
TIMEOUT_S = 5.0
CARGA_BATCH = 16

AMBITOS = ("catalogo", "recomendaciones", "detectados", "descargas", "fichas", "actividad", "inventario",
           "conversaciones", "artefactos", "guardados_x")
URLS_LOOP = ("127.0.0.1", "localhost", "::1")
URL_DEFAULT = "http://127.0.0.1:8737"

AVISO_RESERVA = "La búsqueda por significado no respondió en 5 s; se muestran resultados por palabras"

CADUCIDAD_FICHAS_S = 7 * 24 * 3600  # ficha de caché HF (autor, base_model) caduca a los 7 días
MAX_INDICE = 1500  # cap del índice persistido (las entradas más recientes se conservan)


def _error(codigo, mensaje, modo=None):
    return {
        "version_contrato": VERSION_CONTRATO,
        "error": {"codigo": codigo, "mensaje": mensaje},
        "modo": modo,
        "aviso": None,
        "resultados": [],
        "facetas": [],
        "avisos": [],
        "facetas_filtros": {},
        "recuentos": {},
        "texto_libre": "",
    }


def _entrada_invalida():
    return _error(
        "formato",
        "entrada no válida; use JSON con consulta (≤500 caracteres), ambitos, limite (1-50) y filtros (opcional)",
    )


def _url_servicio():
    return (os.environ.get("GESTOR_EMBEDDINGS_URL") or URL_DEFAULT).rstrip("/")


def _loopback(url):
    m = re.match(r"^(https?)://([^/:]+)(?::(\d+))?(?:/|$)", url)
    if not m:
        return False
    host = m.group(2).lower().strip("[]")
    if host not in URLS_LOOP:
        return False
    puerto = int(m.group(3) or (443 if m.group(1) == "https" else 80))
    return 1 <= puerto <= 65535


def _loopback_conversaciones(url):
    """El texto del historial solo sale al servicio local fijo de EmbeddingGemma."""
    try:
        partes = urlsplit(url)
        puerto = partes.port or 80
        if (partes.scheme != "http" or partes.hostname != "127.0.0.1" or partes.username is not None
                or partes.password is not None or partes.path not in ("", "/")
                or partes.query or partes.fragment):
            return False
        if rutas.aislado():
            return 1 <= puerto <= 65535
        return puerto == 8737
    except (ValueError, OSError, RuntimeError):
        return False


def _validar(datos):
    if not isinstance(datos, dict):
        raise ValueError("no es un objeto JSON")
    consulta = datos.get("consulta")
    if not isinstance(consulta, str):
        raise ValueError("consulta ausente")
    consulta = consulta.strip()
    if not consulta:
        raise ValueError("consulta vacía")
    if len(consulta) > MAX_CONSULTA:
        raise ValueError("consulta demasiado larga")
    ambitos = datos.get("ambitos")
    if not isinstance(ambitos, list) or not ambitos:
        raise ValueError("ambitos ausente o vacío")
    if len(ambitos) != len(set(ambitos)):
        raise ValueError("ambitos duplicados")
    if any(a not in AMBITOS for a in ambitos):
        raise ValueError("ámbito desconocido")
    limite = datos.get("limite")
    if isinstance(limite, bool) or not isinstance(limite, int):
        raise ValueError("limite ausente o no es un entero")
    if not 1 <= limite <= MAX_RESULTADOS_CAP:
        raise ValueError("limite fuera de rango (1-50)")
    filtros = _validar_filtros(datos.get("filtros"))
    directorio_conversaciones = datos.get("directorio_conversaciones")
    if "conversaciones" in ambitos:
        if (not isinstance(directorio_conversaciones, str) or not directorio_conversaciones
                or len(directorio_conversaciones) > 4096 or "\0" in directorio_conversaciones
                or not os.path.isabs(directorio_conversaciones)):
            raise ValueError("directorio de conversaciones no válido")
        normalizado = os.path.normpath(directorio_conversaciones)
        if normalizado != directorio_conversaciones.rstrip(os.sep):
            raise ValueError("directorio de conversaciones no válido")
    elif directorio_conversaciones is not None:
        raise ValueError("directorio de conversaciones inesperado")
    return consulta, ambitos, limite, filtros, directorio_conversaciones


_CLAVES_FILTROS = ("fabricante", "formato", "cuantizacion", "moe", "modalidad", "motor",
                  "tamano_gib", "licencia", "parametros_totales", "parametros_activos", "cabe")


def _validar_filtros(filtros):
    """Validación estricta de `filtros`: claves cerradas, valores dominados.

    Aditivo y opcional (ausente = sin filtros explícitos). Un filtro mal formado
    es entrada inválida (modo texto con error de validación) nunca una faceta ignorada.
    """
    if filtros is None:
        return {}
    if not isinstance(filtros, dict):
        raise ValueError("filtros debe ser un objeto JSON")
    out = {}
    for clave, valor in filtros.items():
        if clave not in _CLAVES_FILTROS:
            raise ValueError(f"faceta desconocida: {clave}")
        if valor is None:
            continue
        if clave == "moe":
            if not isinstance(valor, bool):
                raise ValueError("moe debe ser booleano")
            out[clave] = valor
        elif clave == "cabe":
            if valor is not True:
                raise ValueError("cabe solo admite true")
            out[clave] = True
        elif clave == "tamano_gib":
            if not isinstance(valor, dict):
                raise ValueError("tamano_gib debe ser {min, max}")
            min_ = valor.get("min"); max_ = valor.get("max")
            for k, v in (("min", min_), ("max", max_)):
                if v is not None and (isinstance(v, bool) or not isinstance(v, (int, float)) or v < 0):
                    raise ValueError(f"tamano_gib.{k} no es un número")
            if min_ is None and max_ is None:
                raise ValueError("tamano_gib vacío")
            if min_ is not None and max_ is not None and min_ > max_:
                raise ValueError("tamano_gib incoherente")
            if min_ is not None: out[clave] = {"min": float(min_), "max": float(max_) if max_ is not None else None}
            else: out[clave] = {"min": None, "max": float(max_)}
        elif clave in ("parametros_totales", "parametros_activos"):
            if isinstance(valor, (int, float)) and not isinstance(valor, bool):
                valor = {"min": float(valor)}
            if not isinstance(valor, dict):
                raise ValueError(f"{clave} debe ser un número o {min, max}")
            min_ = valor.get("min")
            for k, v in (("min", min_),):
                if v is not None and (isinstance(v, bool) or not isinstance(v, (int, float)) or v < 0):
                    raise ValueError(f"{clave}.{k} no es un número")
            if min_ is None:
                raise ValueError(f"{clave} vacío")
            out[clave] = {"min": float(min_)}
        elif clave == "formato":
            if not isinstance(valor, str) or valor.strip().lower() not in consultas_facetas.FORMATO_VALIDOS:
                raise ValueError(f"formato «{valor}» no es válido (validos: {', '.join(consultas_facetas.FORMATO_VALIDOS)})")
            out[clave] = valor.strip().lower()
        elif clave == "motor":
            if not isinstance(valor, str) or valor.strip().lower() not in consultas_facetas.MOTORES_VALIDOS:
                raise ValueError(f"motor «{valor}» no es válido (validos: {', '.join(consultas_facetas.MOTORES_VALIDOS)})")
            out[clave] = valor.strip().lower()
        elif clave == "modalidad":
            if not isinstance(valor, str) or valor.strip().lower() not in consultas_facetas.MODALIDADES_VALIDAS:
                raise ValueError(f"modalidad «{valor}» no es válida (validas: {', '.join(consultas_facetas.MODALIDADES_VALIDAS)})")
            out[clave] = valor.strip().lower()
        elif clave == "fabricante":
            if not isinstance(valor, str) or valor.strip().lower() not in fabricantes.tabla():
                raise ValueError("fabricante debe ser una id de la tabla de fabricantes")
            out[clave] = valor.strip().lower()
        elif clave == "licencia":
            if not isinstance(valor, str) or valor.strip().lower() not in consultas_facetas.LICENCIAS_VALIDAS:
                raise ValueError(f"licencia «{valor}» no es válida (validas: {', '.join(consultas_facetas.LICENCIAS_VALIDAS)})")
            out[clave] = valor.strip().lower()
        elif clave == "cuantizacion":
            if not isinstance(valor, str) or not consultas_facetas.CUANT_PATRON.fullmatch(valor.strip()):
                raise ValueError(f"cuantizacion «{valor}» no es válida")
            out[clave] = valor.strip().lower()
        else:
            if not isinstance(valor, str) or not valor.strip():
                raise ValueError(f"{clave} debe ser un texto no vacío")
            out[clave] = valor.strip().lower()
    return out


def _redactar(texto, limite):
    from .estado_sistema import redactar_texto

    valor = redactar_texto(str(texto or ""), limite)
    return valor or ""


def _ficha(texto, limite):
    texto = _redactar(texto, limite)
    return texto


def _doc_catalogo(perfil=None):
    texto_doc = []
    cat = util.leer_json(rutas.CATALOGO, {}) or {}
    modelos = cat.get("modelos", cat) if isinstance(cat, dict) else {}
    fichas_cache = _fichas_hf_cache()
    for ident, spec in (modelos or {}).items():
        if not isinstance(spec, dict):
            continue
        origen = spec.get("origen")
        formato = spec.get("formato")
        if not formato and origen:
            formato = origen
        partes = [
            f"modelo {ident}",
            f"motor {spec.get('motor')}" if spec.get("motor") else None,
            f"contexto {spec.get('contexto')}" if spec.get("contexto") else None,
            f"visión {'sí' if spec.get('vision') else 'no'}" if spec.get("vision") is not None else None,
            f"origen {origen}" if origen else None,
            f"formato {formato}" if formato else None,
            f"pesos {cantidades.disco(spec['pesos_gib'] * cantidades.GIB)}" if spec.get("pesos_gib") else None,
            _ficha(spec.get("descripcion"), 500) or None,
        ]
        texto = "; ".join(p for p in partes if p)
        texto = _redactar(texto, MAX_CHARS_DOC)
        if not texto:
            continue
        titulo = f"{ident}"
        facetas = modelo_metadatos.extraer_inventario(spec, perfil, ident=ident)
        facetas["fabricante"] = _fabricante_de_spec(spec, ident, fichas_cache)
        texto_doc.append({"id": ident, "ambito": "catalogo", "titulo": titulo,
                          "texto": texto, "procedencia": rutas.CATALOGO,
                          "facetas": {k: v for k, v in facetas.items() if v is not None}})
    return texto_doc


def _doc_recomendaciones():
    d = util.leer_json(rutas.estado("recomendaciones.json"), {}) or {}
    docs = []
    for c in (d.get("candidatos") or []) if isinstance(d, dict) else []:
        if not isinstance(c, dict):
            continue
        repo = c.get("repo")
        if not repo:
            continue
        partes = [
            f"modelo {repo}",
            f"formato {c.get('formato')}" if c.get("formato") else None,
            f"motor {c.get('motor')}" if c.get("motor") else None,
            f"contexto {c.get('contexto')}" if c.get("contexto") else None,
            f"memoria {cantidades.memoria(c['memoria_gib'])}" if c.get("memoria_gib") else None,
            f"tok/s {c.get('tok_s')}" if c.get("tok_s") else None,
            f"cuantizacion {c.get('cuantizacion')}" if c.get("cuantizacion") else None,
            f"visión {'sí' if c.get('vision') else 'no'}" if c.get("vision") is not None else None,
            f"licencia {c.get('licencia')}" if c.get("licencia") else None,
            f"parametros {c.get('parametros')}" if c.get("parametros") else None,
            _ficha(c.get("motivo"), 500) or None,
        ]
        texto = "; ".join(p for p in partes if p)
        texto = _redactar(texto, MAX_CHARS_DOC)
        if not texto:
            continue
        facetas = modelo_metadatos.extraer_recomendado(c, d.get("techo_gib"))
        docs.append({"id": repo, "ambito": "recomendaciones", "titulo": repo,
                     "texto": texto, "procedencia": rutas.estado("recomendaciones.json"),
                     "facetas": {k: v for k, v in facetas.items() if v is not None}})
    return docs


def _doc_detectados():
    from . import indice_instalados
    docs = []
    for x in indice_instalados.detectados() or []:
        repo = x.get("repo")
        if not repo:
            continue
        partes = [
            f"detectado {repo}",
            f"formato {x.get('formato')}" if x.get("formato") else None,
            f"visión {'sí' if x.get('vision') else 'no'}" if x.get("vision") is not None else None,
        ]
        texto = _redactar("; ".join(p for p in partes if p), MAX_CHARS_DOC)
        if not texto:
            continue
        facetas = {
            "fabricante": fabricantes.fabricante_de(repo),
            "formato": (str(x["formato"]).lower() if isinstance(x.get("formato"), str) and x.get("formato").lower() != "hf" else None),
            "modalidad": "vision" if x.get("vision") else None,
        }
        docs.append({"id": repo, "ambito": "detectados", "titulo": repo,
                     "texto": texto, "procedencia": rutas.estado("detectados.json"),
                     "facetas": {k: v for k, v in facetas.items() if v is not None}})
    return docs


def _doc_descargas():
    lista = util.leer_json(rutas.estado("descargas.json"), []) or []
    docs = []
    for x in lista if isinstance(lista, list) else []:
        if not isinstance(x, dict):
            continue
        entrada = x.get("entrada") or {}
        resumen = x.get("resumen") or {}
        repo = (entrada.get("repo") if isinstance(entrada, dict) else None) or \
               (resumen.get("que") if isinstance(resumen, dict) else None) or x.get("id")
        if not repo:
            continue
        partes = [
            f"descarga {repo}",
            f"estado {x.get('estado')}" if x.get("estado") else None,
            _ficha(x.get("mensaje"), 500) or None,
            f"ident {x.get('ident')}" if x.get("ident") else None,
        ]
        texto = _redactar("; ".join(p for p in partes if p), MAX_CHARS_DOC)
        if not texto:
            continue
        docs.append({"id": x.get("id") or str(repo), "ambito": "descargas",
                     "titulo": str(repo), "texto": texto,
                     "procedencia": rutas.estado("descargas.json")})
    return docs


def _doc_fichas():
    """Fichas/model cards cacheadas en disco (opcional; no se pide ninguna nueva)."""
    ruta = rutas.estado("fichas.json")
    d = util.leer_json(ruta, None)
    if not isinstance(d, list):
        return []
    docs = []
    for x in d:
        if not isinstance(x, dict):
            continue
        id_ = x.get("id") or x.get("repo")
        texto = _ficha(x.get("text") or x.get("texto") or x.get("descripcion"), MAX_CHARS_DOC)
        if not id_ or not texto:
            continue
        docs.append({"id": str(id_), "ambito": "fichas",
                     "titulo": str(x.get("titulo") or id_),
                     "texto": texto, "procedencia": ruta})
    return docs


def _doc_actividad():
    docs = []
    estado = util.leer_json(rutas.estado("estado.json"), {}) or {}
    if isinstance(estado, dict):
        for ident, info in sorted(estado.items()):
            if not isinstance(info, dict):
                continue
            partes = [f"actividad {ident}"]
            if info.get("resultado"):
                partes.append(_ficha(info["resultado"], 500))
            if info.get("prueba"):
                partes.append(_ficha(info["prueba"], 500))
            texto = _redactar("; ".join(p for p in partes if p), MAX_CHARS_DOC)
            if not texto:
                continue
            docs.append({"id": f"motor-{ident}", "ambito": "actividad", "titulo": ident,
                         "texto": texto, "procedencia": rutas.estado("estado.json")})
    vigilante = util.leer_json(rutas.estado("vigilante.json"), {}) or {}
    if isinstance(vigilante, dict):
        sueltos = vigilante.get("sueltos") or []
        if sueltos:
            texto = _redactar(f"{len(sueltos)} procesos sueltos registrados", MAX_CHARS_DOC)
            if texto:
                docs.append({"id": "vigilante-sueltos", "ambito": "actividad",
                             "titulo": "Procesos sueltos",
                             "texto": texto,
                             "procedencia": rutas.estado("vigilante.json")})
    return docs


def _archivo_indice_conversacion(ident):
    """Nombre oculto y estable del índice privado de una conversación."""
    return f".busqueda-conversaciones-{uuid.UUID(str(ident))}.json"


def _ruta_registro_motores():
    """Resuelve motores.json también cuando este módulo se ejecuta como overlay de pruebas."""
    local = os.path.join(os.path.dirname(__file__), "motores.json")
    if os.path.isfile(local):
        return local
    base = os.environ.get("GESTOR_MODELOS_BASE")
    if base:
        compartido = os.path.join(base, "motores.json")
        if os.path.isfile(compartido):
            return compartido
    return local


_BLOQUEOS_INDICE_LOCK = threading.Lock()
_BLOQUEOS_INDICE_DIRECTORIO: dict[tuple[int, int], threading.Lock] = {}


def _lock_hilo_directorio(estado_dir):
    clave = (estado_dir.st_dev, estado_dir.st_ino)
    with _BLOQUEOS_INDICE_LOCK:
        lock = _BLOQUEOS_INDICE_DIRECTORIO.get(clave)
        if lock is None:
            lock = threading.Lock()
            _BLOQUEOS_INDICE_DIRECTORIO[clave] = lock
        return lock


@contextlib.contextmanager
def _bloquear_indice_conversacion(ruta_indice):
    """Serializa el guardado del índice con el borrado local de la conversación.

    Combina un lock por directorio en memoria (hilos del mismo proceso, donde
    `fcntl.lockf` es por proceso y no excluye hilos) con `fcntl.lockf` (procesos
    distintos, interoperando con Swift).
    """
    directorio = os.path.dirname(ruta_indice)
    fd_directorio = os.open(
        directorio,
        os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0),
    )
    fd_bloqueo = -1
    try:
        estado = os.fstat(fd_directorio)
        if not stat.S_ISDIR(estado.st_mode) or estado.st_uid != os.getuid():
            raise OSError("directorio local no válido")
        lock_hilo = _lock_hilo_directorio(estado)
        with lock_hilo:
            fd_bloqueo = os.open(
                ".busqueda-conversaciones.lock",
                os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
                0o600,
                dir_fd=fd_directorio,
            )
            try:
                estado_bloqueo = os.fstat(fd_bloqueo)
                if not stat.S_ISREG(estado_bloqueo.st_mode) or estado_bloqueo.st_uid != os.getuid():
                    raise OSError("archivo de bloqueo no válido")
                os.fchmod(fd_bloqueo, 0o600)
                fcntl.lockf(fd_bloqueo, fcntl.LOCK_EX)
                try:
                    yield fd_directorio
                finally:
                    fcntl.lockf(fd_bloqueo, fcntl.LOCK_UN)
            finally:
                os.close(fd_bloqueo)
                fd_bloqueo = -1
    finally:
        if fd_bloqueo >= 0:
            os.close(fd_bloqueo)
        os.close(fd_directorio)


def _conversacion_presente_en_directorio(fd_directorio, ruta_indice):
    """Comprueba bajo el bloqueo que la conversación fuente sigue en disco."""
    nombre = os.path.basename(ruta_indice)
    coincidencia = re.fullmatch(r"\.busqueda-conversaciones-([0-9a-fA-F-]{36})\.json", nombre)
    if coincidencia is None:
        return False
    try:
        ident = str(uuid.UUID(coincidencia.group(1)))
        fd = os.open(
            ident + ".json",
            os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
            dir_fd=fd_directorio,
        )
    except (OSError, ValueError):
        return False
    try:
        estado = os.fstat(fd)
        return stat.S_ISREG(estado.st_mode) and estado.st_size <= 10 * 1024 * 1024
    finally:
        os.close(fd)


def _directorio_conversaciones(ruta):
    """Acepta solo un directorio local normal, privado y propiedad de esta cuenta."""
    try:
        normal = os.path.normpath(ruta)
        if normal != ruta.rstrip(os.sep) or os.path.realpath(normal) != normal:
            return None
        fd = os.open(normal, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0))
        try:
            estado = os.fstat(fd)
            if not stat.S_ISDIR(estado.st_mode) or estado.st_uid != os.getuid():
                return None
            os.fchmod(fd, 0o700)
        finally:
            os.close(fd)
        return normal
    except (OSError, TypeError, ValueError):
        return None


def _doc_conversaciones(ruta):
    """Un documento por mensaje visible; no se leen imágenes, rutas ni razonamiento interno."""
    directorio = _directorio_conversaciones(ruta)
    if directorio is None:
        return []
    try:
        fd_dir = os.open(directorio, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0))
    except OSError:
        return []
    docs = []
    try:
        nombres = sorted(os.listdir(fd_dir))
        for nombre in nombres:
            if len(docs) >= MAX_DOCUMENTOS_POR_AMBITO["conversaciones"]:
                break
            if not re.fullmatch(r"[0-9a-fA-F-]{36}\.json", nombre):
                continue
            try:
                ident = str(uuid.UUID(nombre[:-5]))
                fd = os.open(nombre, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0), dir_fd=fd_dir)
            except (OSError, ValueError):
                continue
            try:
                estado = os.fstat(fd)
                if not stat.S_ISREG(estado.st_mode) or estado.st_size > 10 * 1024 * 1024:
                    continue
                with os.fdopen(fd, "r", encoding="utf-8") as archivo:
                    fd = -1
                    documento = json.load(archivo)
            except (OSError, UnicodeError, ValueError, TypeError):
                continue
            finally:
                if fd >= 0:
                    os.close(fd)
            conversacion = documento.get("conversacion") if isinstance(documento, dict) else None
            if not isinstance(conversacion, dict) or str(conversacion.get("id", "")).lower() != ident:
                continue
            titulo = _redactar(conversacion.get("titulo", "Conversación"), 120) or "Conversación"
            mensajes = conversacion.get("mensajes")
            if not isinstance(mensajes, list):
                continue
            for mensaje in mensajes:
                if len(docs) >= MAX_DOCUMENTOS_POR_AMBITO["conversaciones"]:
                    break
                if not isinstance(mensaje, dict) or mensaje.get("interno") is True:
                    continue
                if mensaje.get("rol") not in ("usuario", "modelo"):
                    continue
                texto = _redactar(mensaje.get("texto", ""), MAX_CHARS_DOC)
                if not texto:
                    continue
                docs.append({
                    "id": ident,
                    "ambito": "conversaciones",
                    "titulo": titulo,
                    "texto": texto,
                    "procedencia": "Historial local",
                    "facetas": {},
                    "_ruta_indice": os.path.join(directorio, _archivo_indice_conversacion(ident)),
                })
    finally:
        os.close(fd_dir)
    return docs


def _mediana(valores):
    """Mediana de una lista de números (None si la lista está vacía)."""
    nums = sorted(float(v) for v in valores if isinstance(v, (int, float)))
    if not nums:
        return None
    n = len(nums)
    mitad = n // 2
    if n % 2:
        return nums[mitad]
    return (nums[mitad - 1] + nums[mitad]) / 2.0


def _motores_bloqueados_locales() -> dict:
    """{motor: motivo} de los motores con «bloqueo» que aún no tienen el enlace «actual».

    Duplica la regla de estado._motores_bloqueados() pero con rutas.RUNTIMES (prueba-consciente):
    en modo GESTOR_PRUEBA nunca se lee el registro real de runtimes. El motivo no puede vaciarse:
    si no hay «motivo» se usa «issue», y si tampoco, un texto genérico sin URLs.
    """
    try:
        with open(_ruta_registro_motores(), encoding="utf-8") as f:
            reg = json.load(f)
    except (OSError, ValueError):
        return {}
    res = {}
    for k, v in reg.items():
        if isinstance(v, str) or not isinstance(v, dict):
            continue
        bloqueo = v.get("bloqueo")
        if not isinstance(bloqueo, dict):
            continue
        if os.path.islink(os.path.join(rutas.RUNTIMES, k, "actual")):
            continue
        motivo = bloqueo.get("motivo") or bloqueo.get("issue") or "una corrección del fabricante"
        res[k] = _redactar(str(motivo), 500) or "una corrección del fabricante"
    return res


def _doc_inventario(perfil=None):
    """Un documento por modelo (catálogo) y uno por motor (motores.json).

    Data puramente local: sin red ni lecturas del Llavero ni de cuentas. «benchmark» y «prefill»
    se resumen desde medidas.representativas(); el texto pasa por _redactar (tokens/URLs).
    """
    from . import medidas
    from .estado import nombre_bonito, opciones_contexto, niveles_razonamiento
    from . import estado_sistema  # La versión del texto se lee del runtime, nunca una cifra fija

    docs = []

    cat = util.leer_json(rutas.CATALOGO, {}) or {}
    modelos = cat.get("modelos", cat) if isinstance(cat, dict) else {}
    medidas_rep = medidas.representativas()
    bloqueados = _motores_bloqueados_locales()

    for ident, spec in (modelos or {}).items():
        if not isinstance(spec, dict) or spec.get("ambiguo"):
            continue
        motor = spec.get("motor_elegido") or spec.get("motor")
        nombre = nombre_bonito(ident)
        contexto = spec.get("contexto")
        motores = sorted(spec.get("motores") or {})
        motores_bloqueados = {k: v for k, v in bloqueados.items() if k in (spec.get("motores") or {})}

        medidas_modelo = medidas_rep.get(ident) or {}
        medido_motor = medidas_modelo.get(motor) or {}
        benchmark = medido_motor.get("benchmark") or {}
        prefill = medido_motor.get("prefill") or {}
        mediana_prefill = _mediana([(v or {}).get("prefill_frio_tok_s")
                                    for v in (prefill.get("resumen") or {}).values()])

        tok_s = benchmark.get("tok_s_mediana") or spec.get("tok_s_medido")
        partes = [f"modelo {ident}", f"nombre {nombre}"]
        partes.append(f"motor elegido {motor}" if motor else "motor elegido —")
        if motores:
            partes.append(f"motores {', '.join(motores)}")
        if motores_bloqueados:
            partes.append("motores bloqueados: " + ", ".join(
                f"{k} ({v})" for k, v in sorted(motores_bloqueados.items())))
        if contexto:
            opts = opciones_contexto(spec)
            partes.append(f"contexto {contexto} (opciones: {', '.join(str(o) for o in opts)})" if opts
                          else f"contexto {contexto}")
        partes.append(f"visión {'sí' if spec.get('vision') else 'no'}")
        niveles = niveles_razonamiento(spec)
        if niveles:
            partes.append("niveles: " + ", ".join(f"{n} ({e})" for n, e in niveles))
        if tok_s:
            partes.append(f"tok/s {tok_s}")
        if benchmark.get("tok_s_mediana"):
            calidad = benchmark.get("calidad")
            partes.append(f"benchmark {benchmark['tok_s_mediana']} tok/s"
                          + (f" — calidad {calidad}" if calidad else ""))
        if mediana_prefill:
            vals = [(v or {}).get("prefill_frio_tok_s") for v in (prefill.get("resumen") or {}).values()
                    if isinstance((v or {}).get("prefill_frio_tok_s"), (int, float))]
            partes.append(f"prefill frío ~{mediana_prefill} tok/s en {len(vals)} longitudes")
        if spec.get("pesos_gib"):
            partes.append(f"pesos {cantidades.disco(spec['pesos_gib'] * cantidades.GIB)}")
        if spec.get("formato"):
            partes.append(f"formato {spec['formato']}")
        notas = _ficha(spec.get("notas"), 500)
        if notas:
            partes.append(notas)
        texto = _redactar("; ".join(p for p in partes if p), MAX_CHARS_DOC)
        if not texto:
            continue
        titulo = f"{ident}"
        facetas = modelo_metadatos.extraer_inventario(spec, perfil, ident=ident)
        facetas["fabricante"] = _fabricante_de_spec(spec, ident, _fichas_hf_cache())
        docs.append({"id": ident, "ambito": "inventario", "titulo": titulo,
                     "texto": texto, "procedencia": rutas.CATALOGO,
                     "facetas": {k: v for k, v in facetas.items() if v is not None}})

    ruta_motores = _ruta_registro_motores()
    try:
        with open(ruta_motores, encoding="utf-8") as f:
            registrados = json.load(f)
    except (OSError, ValueError):
        registrados = {}

    versiones = util.leer_json(rutas.estado("versiones.json"), {}) or {}
    for ident, info in sorted(registrados.items()):
        if isinstance(info, str) or not isinstance(info, dict) or ident.startswith("_"):
            continue
        bloqueo = bloqueados.get(ident)
        partes = [f"motor {ident}", f"nombre {info.get('nombre', ident)}"]
        if info.get("gestion"):
            partes.append(f"gestión {info['gestion']}")
        partes.append(f"experimental: {'sí' if info.get('experimental') else 'no'}")
        if bloqueo:
            partes.append(f"bloqueo: bloqueado ({bloqueo})")
        else:
            partes.append("bloqueo: no")
        if versiones.get(ident):
            partes.append(f"versión {versiones[ident]}")
        nota = _ficha(estado_sistema.con_version_instalada(info.get("nota"), info), 500)
        if nota:
            partes.append(nota)
        texto = _redactar("; ".join(p for p in partes if p), MAX_CHARS_DOC)
        if not texto:
            continue
        docs.append({"id": f"motor-{ident}", "ambito": "inventario", "titulo": ident,
                     "texto": texto, "procedencia": ruta_motores})

    return docs


class _SinRedirects(urllib.request.HTTPRedirectHandler):
    """Impide seguir 3xx: un 3xx produce HTTPError que _post_embeddings captura → texto."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _documentos(ambitos, perfil=None, directorio_conversaciones=None):
    docs = []
    lectores = {
        "catalogo": lambda: _doc_catalogo(perfil),
        "recomendaciones": _doc_recomendaciones,
        "detectados": _doc_detectados,
        "descargas": _doc_descargas,
        "fichas": _doc_fichas,
        "actividad": _doc_actividad,
        "inventario": lambda: _doc_inventario(perfil),
        "conversaciones": lambda: _doc_conversaciones(directorio_conversaciones),
    }
    for ambito in ambitos:
        tope = MAX_DOCUMENTOS_POR_AMBITO.get(ambito, 100)
        docs.extend(lectores[ambito]()[:tope])
    return docs


def _hash(texto):
    return hashlib.sha256(texto.encode("utf-8")).hexdigest()


def _fichas_hf_cache():
    """Fichas HF cacheadas en disco (estado busqueda/fichas-hf.json), solo si son válidas.

    {repo: {autor, base_model, fecha}} — el autor y la familia base se escriben por otros
    componentes (sin red desde la búsqueda); caduca a los CADUCIDAD_FICHAS_S (7 días).
    Sin escritura de red, sin lectura del Llavero: solo la caché local.
    """
    datos = util.leer_json(rutas.estado("busqueda/fichas-hf.json"), None)
    if not isinstance(datos, dict):
        return {}
    ahora = time.time()
    frescas = {}
    for repo, ficha in datos.items():
        if not isinstance(repo, str) or not isinstance(ficha, dict):
            continue
        try:
            if not util.reciente(ficha.get("fecha"), CADUCIDAD_FICHAS_S, ahora):
                continue
        except (TypeError, ValueError):
            continue
        frescas[repo] = ficha
    return frescas


def _fabricante_de_spec(spec, ident, fichas_cache=None):
    """Orden: repo (de origen_descarga) → caché de ficha (base_model) → tokens del ident.

    Sin inventar: si ninguna vía resuelve, None. Los empaquetadores (mlx-community,
    lmstudio-community, …) se omiten en fabricante_de (son orgs, no fabricantes).
    """
    repo = None
    origen_descarga = spec.get("origen_descarga")
    if isinstance(origen_descarga, dict):
        repo = origen_descarga.get("repo")
    elif isinstance(origen_descarga, str):
        repo = origen_descarga
    if isinstance(repo, str) and repo.strip():
        origen = repo.split("/", 1)[0].lower()
        if origen in fabricantes.ORGS_PACKERS:
            # Un empaquetador re-cuantiza/re-etiqueta: tokens del nombre NO dicen quién hizo el modelo.
            # Se usa solo la caché de ficha (base_model). Si no hay caché, no se adivina.
            fichas = fichas_cache if fichas_cache is not None else _fichas_hf_cache()
            ficha = fichas.get(repo)
            if isinstance(ficha, dict):
                base = ficha.get("base_model")
                if isinstance(base, str) and base.strip():
                    fabricante = fabricantes.fabricante_de(base)
                    if fabricante:
                        return fabricante
            return None
        fabricante = fabricantes.fabricante_de(repo)
        if fabricante:
            return fabricante
        fichas = fichas_cache if fichas_cache is not None else _fichas_hf_cache()
        ficha = fichas.get(repo)
        if isinstance(ficha, dict):
            base = ficha.get("base_model")
            if isinstance(base, str) and base.strip():
                fabricante = fabricantes.fabricante_de(base)
                if fabricante:
                    return fabricante
    return fabricantes.fabricante_de(ident) if ident else None


def _cargar_indice(ruta=None):
    """Índice recuperado del disco, saneado y acotado a MAX_INDICE entradas más recientes."""
    ruta = ruta or rutas.estado("busqueda/index.json")
    try:
        fd = os.open(ruta, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        try:
            estado = os.fstat(fd)
            if not stat.S_ISREG(estado.st_mode) or estado.st_size > 128 * 1024 * 1024:
                return {"version": 1, "documentos": {}}
            with os.fdopen(fd, "r", encoding="utf-8") as archivo:
                fd = -1
                d = json.load(archivo)
        finally:
            if fd >= 0:
                os.close(fd)
    except (OSError, UnicodeError, ValueError, TypeError):
        d = None
    if not isinstance(d, dict):
        return {"version": 1, "documentos": {}}
    docs = d.get("documentos")
    if not isinstance(docs, dict):
        docs = {}
    saneados = {}
    for h, v in docs.items():
        if isinstance(v, dict) and isinstance(v.get("embedding"), list) and isinstance(v.get("texto"), str):
            saneados[h] = {"embedding": v["embedding"], "texto": v["texto"],
                           "fecha": v.get("fecha") if isinstance(v.get("fecha"), (int, float)) else None}
    if len(saneados) > MAX_INDICE:
        # Conservar las entradas más recientes; sin fecha, conservar el orden de par.
        ordenadas = sorted(saneados.items(),
                          key=lambda kv: (kv[1]["fecha"] is not None, kv[1]["fecha"] or 0.0),
                          reverse=True)
        saneados = dict(ordenadas[:MAX_INDICE])
    return {"version": 1, "documentos": saneados}


def _guardar_indice(indice, ruta=None):
    """Persiste el índice saneado (tope MAX_INDICE, fecha) con 0600 y 0700 (carpeta)."""
    ruta = ruta or rutas.estado("busqueda/index.json")
    carpeta = os.path.dirname(ruta)
    os.makedirs(carpeta, exist_ok=True)
    os.chmod(carpeta, 0o700)
    if os.path.islink(ruta):
        raise OSError("el índice no es un archivo regular")
    docs = indice.get("documentos") or {}
    if len(docs) > MAX_INDICE:
        ordenadas = sorted(docs.items(),
                          key=lambda kv: (kv[1].get("fecha") is not None, kv[1].get("fecha") or 0.0),
                          reverse=True)
        docs = dict(ordenadas[:MAX_INDICE])
        indice = {"version": 1, "documentos": docs}
    util.guardar_json(ruta, indice, modo=0o600)


def _extraer_vectores(datos, n):
    """Valida la respuesta de /v1/embeddings y devuelve los vectores en orden de entrada.

    Devuelve None si la forma es inesperada: longitud de data ≠ n, índices fuera de rango,
    duplicados, o embedding con entradas no numéricas.
    """
    data = datos.get("data") if isinstance(datos, dict) else None
    if not isinstance(data, list) or len(data) != n:
        return None
    por_index = {}
    for x in data:
        if not isinstance(x, dict):
            return None
        idx = x.get("index")
        emb = x.get("embedding")
        if not isinstance(idx, int) or isinstance(idx, bool) or idx < 0 or idx >= n:
            return None
        if idx in por_index:
            return None
        if not isinstance(emb, list) or not emb:
            return None
        for v in emb:
            if isinstance(v, bool) or not isinstance(v, (int, float)):
                return None
        por_index[idx] = emb
    if len(por_index) != n:
        return None
    vectores = [por_index[i] for i in range(n)]
    dims = {len(v) for v in vectores}
    if len(dims) != 1:
        return None
    return vectores


def _post_embeddings(url, cuerpo, timeout):
    """Una petición POST por lote; solo loopback. None si no responde a tiempo o si el puerto de Brida es de otro."""
    from . import embeddings_servicio
    url = url.rstrip("/")
    if not _loopback(url) or not embeddings_servicio.de_fiar(url):
        return None
    datos = json.dumps(cuerpo).encode("utf-8")
    req = urllib.request.Request(
        url + "/v1/embeddings",
        data=datos,
        method="POST",
        headers={"Content-Type": "application/json", "Accept": "application/json"},
    )
    # Solo loopback: un proxy del sistema o una redirección nunca sacan textos fuera del
    # ámbito permitido. Se construye un opener de una vez por petición con ProxyHandler({})
    # (que ignora los variables http_proxy/HTTPS_PROXY del entorno) y un HTTPRedirectHandler
    # que no siguen 3xx: cualquier 3xx produce HTTPError y se cae al modo texto.
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        _SinRedirects(),
    )
    try:
        with opener.open(req, timeout=timeout) as r:
            return json.load(r)
    except Exception:
        return None


def _embeddings(url, textos, deadline, modelo):
    """Devuelve (índices_ok, vectores) para los lotes que llegan válidos, o ([], []).

    `nuevos[i]` lleva el índice global de la lista de `textos` de cada documento embebido. El
    presupuesto de 5 s es global: cada lote reparte el tiempo que queda y, al fallar, se
    conserva lo ya calculado (el índice avanza aun con presupuesto agotado). La forma de la
    respuesta se valida (índices 0..n-1 únicos, dims uniformes): una respuesta malformada
    corta el lote, nunca miente por estructura.
    """
    indices_ok: list[int] = []
    vectores: list[list[float]] = []
    for i in range(0, len(textos), CARGA_BATCH):
        lote = textos[i:i + CARGA_BATCH]
        restante = deadline - time.time()
        if restante <= 0.05:
            break
        cuerpo = {"model": modelo, "input": lote, "task": "document"}
        datos = _post_embeddings(url, cuerpo, restante)
        if not isinstance(datos, dict):
            break
        lote_vectores = _extraer_vectores(datos, len(lote))
        if lote_vectores is None:
            break
        for j, vec in enumerate(lote_vectores):
            indices_ok.append(i + j)
            vectores.append(vec)
    return indices_ok, vectores


def _cosine(a, b):
    dot = 0.0
    na = 0.0
    nb = 0.0
    for x, y in zip(a, b):
        dot += x * y
        na += x * x
        nb += y * y
    if not na or not nb:
        return 0.0
    return dot / (math.sqrt(na) * math.sqrt(nb))


def _score_literal(consulta, texto, titulo):
    términos = consulta.lower().split()
    if not términos:
        return 0.0
    cuerpo = f"{titulo} {texto}".lower()
    aciertos = sum(1 for t in términos if re.search(rf"\b{re.escape(t)}\b", cuerpo))
    base = aciertos / len(términos)
    if consulta.lower() in cuerpo:
        base = min(base + 0.5, 1.0)
    return round(base, 4)


def _fragmento(texto):
    texto = " ".join(str(texto).split())
    return texto[:MAX_CHARS_FRAGMENTO]


# Claves de faceta que se cuentan en la salida: las mismas que acepta «filtros».
_CLAVES_RECUENTO = ("fabricante", "formato", "cuantizacion", "moe", "modalidad", "motor",
                    "licencia", "cabe", "cabe_fuente")


def _unicos_por_modelo(docs):
    """Un modelo aparece una vez. `docs` llega ordenado por puntuación: el primero de cada modelo
    es el mejor y su fila lleva los ámbitos donde aparece, en el orden de la puntuación."""
    mejores = {}
    for d in docs:
        if d["id"] not in mejores:
            mejores[d["id"]] = dict(d, ambitos=[d["ambito"]])
        elif d["ambito"] not in mejores[d["id"]]["ambitos"]:
            mejores[d["id"]]["ambitos"].append(d["ambito"])
    return list(mejores.values())


def _recuentos(docs):
    """Recuentos por faceta sobre TODO el conjunto filtrado, no solo sobre los resultados devueltos.
    Cada modelo cuenta una vez aunque llegue por varios ámbitos."""
    cuentas = {clave: {} for clave in _CLAVES_RECUENTO}
    vistos = set()
    for d in docs:
        if d["id"] in vistos:
            continue
        vistos.add(d["id"])
        facetas_doc = d.get("facetas") or {}
        for clave in _CLAVES_RECUENTO:
            valor = facetas_doc.get(clave)
            if valor is None:
                continue
            texto = ("true" if valor else "false") if isinstance(valor, bool) else str(valor)
            cuentas[clave][texto] = cuentas[clave].get(texto, 0) + 1
    return {clave: v for clave, v in cuentas.items() if v}


def _resultado_artefactos(r):
    """Resultado de artefactos_busqueda → contrato `busqueda_semantica` (id, ambito, ambitos,
    título, puntuación, procedencia, fragmento, facetas; nunca inventa datos)."""
    ruta_logica = r.get("ruta_logica") or ""
    titulo = os.path.basename(ruta_logica) or ruta_logica or "artefacto"
    prompt = r.get("prompt") or ""
    modalidad = r.get("modalidad")
    proyecto = r.get("proyecto")
    facetas = {}
    if isinstance(modalidad, str) and modalidad:
        facetas["modalidad"] = modalidad
    if isinstance(proyecto, str) and proyecto:
        facetas["proyecto"] = proyecto
    return {
        "id": r.get("id") or ruta_logica,
        "ambito": "artefactos",
        "ambitos": ["artefactos"],
        "titulo": titulo,
        "puntuacion": round(float(r.get("score") or 0.0), 4),
        "procedencia": ruta_logica,
        "fragmento": _fragmento(prompt or ruta_logica),
        "facetas": facetas,
    }


def _aviso_artefactos(estado_valor, resultados):
    if estado_valor in ("sin_indice", "fallido"):
        return f"El índice de archivos no está listo ({estado_valor})"
    if not resultados:
        return "Ningún archivo coincide con la búsqueda"
    return None


def _buscar_con_artefactos(consulta, ambitos, limite, filtros_explicitos, directorio_conversaciones):
    """Ámbito «artefactos»: delega en artefactos_busqueda (un índice, un embedding).

    Puro (ámbito único): salida directa, sin canalización estándar.
    Mixto: la canalización estándar corre para el resto y el ranking se une al final.
    El error de la delegación se propaga tal cual (contrato tipado, nunca silencioso).
    """
    from . import artefactos_busqueda as _art

    restantes = [a for a in ambitos if a != "artefactos"]

    if restantes:
        datos = {"consulta": consulta, "ambitos": restantes, "limite": limite}
        if filtros_explicitos:
            datos["filtros"] = filtros_explicitos
        if "conversaciones" in restantes:
            datos["directorio_conversaciones"] = directorio_conversaciones
        base = buscar(datos)
        if base.get("error"):
            return base
    else:
        base = None

    try:
        estado_resp = _art.estado()
    except Exception:
        estado_resp = {"estado_indice": "fallido"}
    estado_valor = (estado_resp or {}).get("estado_indice") or "fallido"
    try:
        resp = _art.consultar({"consulta": {"texto": consulta}, "limite": limite})
    except Exception:
        resp = {"estado": "error", "error": {"codigo": "servicio", "mensaje": "la búsqueda por significado falló"}}

    if isinstance(resp, dict) and resp.get("estado") == "error":
        err = resp.get("error") if isinstance(resp.get("error"), dict) else {}
        return _error(err.get("codigo") or "servicio", err.get("mensaje") or "la búsqueda de archivos falló")

    resultados_art = [_resultado_artefactos(r) for r in (resp.get("resultados") or [])] if isinstance(resp, dict) else []

    if base is None:
        # Ámbito puro: salida directa (mismo contrato `busqueda_semantica`, sin fingir
        # texto o recuentos).
        parsed = consultas_facetas.analizar(consulta)
        facetas = dict(parsed["facetas"])
        facetas.update(filtros_explicitos)
        facetas = {k: v for k, v in facetas.items()
                   if v is not None and not (isinstance(v, dict) and all(x is None for x in v.values()))}
        etiquetas = consultas_facetas.etiquetas_de(facetas)
        aviso = _aviso_artefactos(estado_valor, resultados_art)
        salida = {
            "version_contrato": VERSION_CONTRATO,
            "error": None,
            "modo": "semantico" if resultados_art else "texto",
            "aviso": aviso,
            "resultados": resultados_art[:limite],
            "facetas": etiquetas,
            "avisos": list(parsed["avisos"]),
            "facetas_filtros": {k: v for k, v in facetas.items() if v is not None},
            "recuentos": _recuentos([{"id": r["id"], "facetas": r.get("facetas") or {}} for r in resultados_art]),
            "texto_libre": (parsed["texto_libre"] or "").strip() or consulta,
        }
        return salida

    return _unir(base, resultados_art, limite, _aviso_artefactos(estado_valor, resultados_art))


def _unir(base, otros, limite, aviso):
    """Mixto: fusiona con la búsqueda de los demás ámbitos, ordena por puntuación (desempate por id) y aplica el límite."""
    resultados = (base.get("resultados") or []) + otros
    resultados.sort(key=lambda r: (-r["puntuacion"], r["id"] or ""))
    resultados = resultados[:limite]

    salida = dict(base)
    salida["resultados"] = resultados
    salida["recuentos"] = _recuentos([{"id": r["id"], "facetas": r.get("facetas") or {}} for r in resultados])
    if aviso:
        aviso_base = salida.get("aviso")
        salida["aviso"] = aviso if not aviso_base else f"{aviso_base} {aviso}"
    return salida


def _resultado_guardado_x(g):
    """Una publicación guardada → contrato `busqueda_semantica`. Lo escrito es de otra persona: sale
    redactado y como dato."""
    return {
        "id": g["id"],
        "ambito": "guardados_x",
        "ambitos": ["guardados_x"],
        "titulo": f"@{g['autor']}" if g.get("autor") else "X",
        "puntuacion": g.get("parecido", 1.0),
        "procedencia": g.get("enlace") or "",
        "fragmento": _redactar(g.get("resumen") or g.get("texto"), MAX_CHARS_FRAGMENTO),
        "facetas": {},
    }


def _buscar_con_guardados_x(consulta, ambitos, limite, filtros_explicitos, directorio_conversaciones):
    """Ámbito «guardados_x»: la lectura, el índice y la caída a palabras son los de `guardados_x`.

    Solo, la consulta llega entera («Qwen» no es aquí una faceta). Una publicación no tiene datos de modelo, así que con
    filtros explícitos no sale ninguna, como cualquier documento sin ese dato.
    """
    from . import guardados_x

    base = None
    if restantes := [a for a in ambitos if a != "guardados_x"]:
        datos = {"consulta": consulta, "ambitos": restantes, "limite": limite, "filtros": filtros_explicitos}
        if "conversaciones" in restantes:
            datos["directorio_conversaciones"] = directorio_conversaciones
        base = buscar(datos)
        if base.get("error"):
            return base
    x = guardados_x.consultar({"version_contrato": 1, "texto": consulta, "por_significado": True, "limite": limite})
    if x["error"]:
        return _error(x["error"]["codigo"], x["error"]["mensaje"])
    resultados = [] if filtros_explicitos else [_resultado_guardado_x(g) for g in x["guardados"]]
    if base is not None:
        salida = _unir(base, resultados, limite, x["aviso"])
        # Con un lado por palabras, las puntuaciones no son todas parecidos: no se presenta como semántica.
        return salida if x["modo"] == "semantico" else {**salida, "modo": "texto"}
    return {
        "version_contrato": VERSION_CONTRATO,
        "error": None,
        "modo": x["modo"],
        "aviso": x["aviso"] or (None if x["total"] else "No hay documentos en disco para los ámbitos pedidos"),
        "resultados": resultados,
        "facetas": consultas_facetas.etiquetas_de(filtros_explicitos),
        "avisos": [],
        "facetas_filtros": filtros_explicitos,
        "recuentos": {},
        "texto_libre": consulta,
    }


def buscar(datos):
    """Contrato `busqueda_semantica` con facetas. Nunca lanza: errores tipados, sin
    secretos."""
    try:
        consulta, ambitos, limite, filtros_explicitos, directorio_conversaciones = _validar(datos)
    except Exception:
        return _entrada_invalida()

    if "guardados_x" in ambitos:
        return _buscar_con_guardados_x(consulta, ambitos, limite, filtros_explicitos, directorio_conversaciones)

    if "artefactos" in ambitos:
        # El ámbito «artefactos» delega a artefactos_busqueda (un solo índice y un solo embedding); la
        # canalización estándar de documentos no toca media ni estándares por artefacto.
        return _buscar_con_artefactos(consulta, ambitos, limite, filtros_explicitos,
                                      directorio_conversaciones)

    salida = {
        "version_contrato": VERSION_CONTRATO,
        "error": None,
        "modo": "semantico",
        "aviso": None,
        "resultados": [],
        "facetas": [],
        "avisos": [],
        "facetas_filtros": {},
        "recuentos": {},
        "texto_libre": "",
    }

    # En una búsqueda limitada al historial, los nombres de modelos no son facetas:
    # «Qwen» y «MLX» deben llegar intactos al embedding de la conversación. En
    # búsquedas mixtas se conserva el parser `busqueda_semantica` para los demás
    # ámbitos.
    if ambitos == ["conversaciones"]:
        parsed = {"facetas": {}, "texto_libre": consulta, "avisos": []}
    else:
        # La consulta natural se traduce a facetas («MoE de Qwen en MLX que quepa»).
        parsed = consultas_facetas.analizar(consulta)
    facetas = dict(parsed["facetas"])
    facetas.update(filtros_explicitos)  # filtros explícitos: override del parser
    facetas = {k: v for k, v in facetas.items()
               if v is not None and not (isinstance(v, dict) and all(x is None for x in v.values()))}
    etiquetas_facetas = consultas_facetas.etiquetas_de(facetas)
    texto_semantico = (parsed["texto_libre"] or "").strip()
    # Sin texto libre real (todo facetas/stopwords): no hay nada que reemplazar la
    # consulta → no se calcula embedding de consulta (modo texto), solo filtros.
    modo_texto_solo_filtros = not texto_semantico

    try:
        perfil = None
        if "cabe" in facetas:
            try:
                from . import memoria
                perfil = memoria.perfil_para_modelos()
            except Exception:
                perfil = None
        docs = _documentos(ambitos, perfil, directorio_conversaciones)
    except Exception:
        docs = []

    salida["facetas"] = etiquetas_facetas
    salida["avisos"] = list(parsed["avisos"])

    url = _url_servicio().rstrip("/")
    servicio_permitido = _loopback(url) and (
        "conversaciones" not in ambitos or _loopback_conversaciones(url)
    )

    if not docs:
        salida["modo"] = "texto"
        salida["aviso"] = "No hay documentos en disco para los ámbitos pedidos"
        return salida

    consulta_norm = consulta.lower()
    deadline = time.time() + TIMEOUT_S
    ruta_global = rutas.estado("busqueda/index.json")
    indices = {}
    nuevos = []
    for d in docs:
        ruta_indice = d.get("_ruta_indice") or ruta_global
        d["_ruta_indice"] = ruta_indice
        if ruta_indice not in indices:
            indices[ruta_indice] = _cargar_indice(ruta_indice)
        cache = indices[ruta_indice]["documentos"]
        h = _hash(d["texto"])
        entrada_cache = cache.get(h)
        if entrada_cache and entrada_cache.get("texto") == d["texto"]:
            d["_h"] = h
            d["_vec"] = entrada_cache["embedding"]
        else:
            d["_h"] = h
            d["_vec"] = None
            d["_vector_nuevo"] = False
            nuevos.append(d)

    url_servico = url
    modo_semantico = True

    # Consulta: una petición (solo si hay texto libre real y el servicio responde en loopback).
    consulta_vec = None

    if texto_semantico and servicio_permitido:
        try:
            restante = deadline - time.time()
            if restante <= 0.05:
                raise TimeoutError()
            cuerpo_consulta = {
                "model": "embeddinggemma-2:query",
                "input": [texto_semantico],
                "task": "query",
            }
            datos_q = _post_embeddings(url_servico, cuerpo_consulta, restante)
            if not isinstance(datos_q, dict):
                raise ConnectionError()
            vectores_q = _extraer_vectores(datos_q, 1)
            if vectores_q is None:
                raise ConnectionError()
            consulta_vec = vectores_q[0]
        except Exception:
            consulta_vec = None

    # Documentos nuevos: lotes de CARGA_BATCH, con el mismo presupuesto de 5 s.
    # Partial-keep: un lote que falla corta la ronda pero conserva los vectores de los lotes
    # ya validados (el índice avanza entre consultas).
    if consulta_vec is not None and nuevos:
        indices_ok, vectores_docs = _embeddings(url_servico, [d["texto"] for d in nuevos],
                                                deadline, "embeddinggemma-2:document")
        for i, vec in zip(indices_ok, vectores_docs):
            nuevos[i]["_vec"] = vec
            nuevos[i]["_vector_nuevo"] = True
    elif consulta_vec is None:
        modo_semantico = False

    # Embed-then-filter. Los vectores se calculan sobre TODOS los documentos (para no
    # romper el índice incremental); las facetas filtran aquí, en la puntuación.
    docs_todos = docs

    # El historial conserva un índice por conversación junto a su JSON. Así el borrado
    # elimina también el vector, y los cambios de mensaje se concilian por hash sin releer
    # ni reembeder los mensajes que no cambiaron.
    por_indice = {}
    for documento in docs_todos:
        por_indice.setdefault(documento["_ruta_indice"], []).append(documento)
    conversaciones_borradas = set()
    for ruta_indice, documentos in por_indice.items():
        cache = indices[ruta_indice]["documentos"]
        privado = any(d["ambito"] == "conversaciones" for d in documentos)
        if privado:
            actualizados = {}
            ahora = time.time()
            for d in documentos:
                entrada = cache.get(d["_h"])
                if entrada and entrada.get("texto") == d["texto"]:
                    actualizados[d["_h"]] = entrada
                elif d.get("_vector_nuevo") and d.get("_vec") is not None:
                    actualizados[d["_h"]] = {"embedding": d["_vec"], "texto": d["texto"], "fecha": ahora}
            try:
                # El borrado usa el mismo bloqueo del directorio: comprobamos siempre bajo
                # bloqueo que la conversación sigue en disco para no recrear un índice huérfano
                # ni devolver en los resultados una conversación borrada durante la búsqueda.
                with _bloquear_indice_conversacion(ruta_indice) as fd_directorio:
                    if not _conversacion_presente_en_directorio(fd_directorio, ruta_indice):
                        conversaciones_borradas.add(ruta_indice)
                        continue
                    if actualizados != cache:
                        _guardar_indice({"version": 1, "documentos": actualizados}, ruta_indice)
            except Exception:
                conversaciones_borradas.add(ruta_indice)
            continue

        if not any(d.get("_vector_nuevo") for d in documentos):
            continue
        try:
            indice = {"version": 1, "documentos": {}}
            ahora = time.time()
            for d in documentos:
                h = d["_h"]
                if d.get("_vector_nuevo") and d.get("_vec") is not None:
                    indice["documentos"][h] = {"embedding": d["_vec"], "texto": d["texto"], "fecha": ahora}
                else:
                    entrada = cache.get(h)
                    if entrada and entrada.get("texto") == d["texto"]:
                        indice["documentos"][h] = entrada
            for h, v in cache.items():
                if h not in indice["documentos"]:
                    indice["documentos"][h] = v
            _guardar_indice(indice, ruta_indice)
        except Exception:
            pass

    if conversaciones_borradas:
        docs_todos = [
            d for d in docs_todos
            if not (d["ambito"] == "conversaciones" and d.get("_ruta_indice") in conversaciones_borradas)
        ]
        if not docs_todos:
            salida["modo"] = "semantico" if modo_semantico else "texto"
            salida["aviso"] = "No hay documentos en disco para los ámbitos pedidos"
            salida["resultados"] = []
            salida["facetas_filtros"] = {k: v for k, v in facetas.items() if v is not None}
            salida["texto_libre"] = parsed.get("texto_libre", "")
            salida["recuentos"] = {}
            return salida

    docs = [d for d in docs_todos if consultas_facetas.aplicar_filtro(facetas, d.get("facetas"))]
    salida["facetas_filtros"] = {k: v for k, v in facetas.items() if v is not None}
    salida["texto_libre"] = parsed.get("texto_libre", "")
    salida["recuentos"] = _recuentos(docs)

    if not docs:
        salida["modo"] = "semantico" if modo_semantico else "texto"
        salida["aviso"] = "Ningún documento cumple las facetas: " + ", ".join(etiquetas_facetas)
        salida["resultados"] = []
        return salida

    # Dim guard: nunca puntuar vectores de dimensiones distintas (zip silencioso).
    consulta_dims = len(consulta_vec) if consulta_vec is not None else None
    docs_vec = [d for d in docs if d.get("_vec") is not None
                and consulta_dims is not None
                and len(d["_vec"]) == consulta_dims]
    # Semántico solo si todos los documentos filtrados tienen vector válido (puntuación honesta).
    modo_semantico = (consulta_vec is not None and bool(docs_vec)
                      and len(docs_vec) == len(docs))

    if modo_semantico:
        # Puntuación única: coseno entre la consulta y el documento (sin peso fijo);
        # desempate léxico — la puntuación del texto solo reordena empates exactos.
        for d in docs_vec:
            d["_score"] = _cosine(consulta_vec, d["_vec"])
            d["_literal"] = _score_literal(consulta_norm, d["texto"], d["titulo"])
        salida["modo"] = "semantico"
        salida["aviso"] = None
        docs = docs_vec
    else:
        salida["modo"] = "texto"
        if modo_texto_solo_filtros:
            salida["aviso"] = "Solo hay filtros, sin texto que buscar: se muestran resultados por palabras"
        elif not servicio_permitido:
            salida["aviso"] = "La dirección del servicio no está en este Mac: se muestran resultados por palabras"
        else:
            salida["aviso"] = AVISO_RESERVA
        # No se descarta ningún documento que pasó el filtro de facetas: la puntuación literal
        # ordena, no filtra (un filtro de solo facetas no debe descartar un documento que lo cumple).
        for d in docs:
            d["_score"] = _score_literal(consulta_norm, d["texto"], d["titulo"])

    if salida["modo"] == "semantico":
        docs.sort(key=lambda d: (-d["_score"], -d.get("_literal", 0.0), d["id"]))
    else:
        docs.sort(key=lambda d: (-d["_score"], d["id"]))
    docs = _unicos_por_modelo(docs)
    resultados = []
    for d in docs[:limite]:
        resultados.append({
            "id": d["id"],
            "ambito": d["ambito"],
            "ambitos": d["ambitos"],
            "titulo": d["titulo"],
            "puntuacion": round(d["_score"], 4),
            "procedencia": d["procedencia"],
            "fragmento": _fragmento(d["texto"]),
            "facetas": d.get("facetas") or {},
        })
    salida["resultados"] = resultados
    return salida


def buscar_desde_stdin(stdin=None):
    """Contrato `busqueda_semantica` desde stdin JSON (≤ 16 KiB). Nunca lanza."""
    try:
        texto = (stdin or sys.stdin).read(MAX_STDIN + 1)
    except Exception:
        return _entrada_invalida()
    if len(texto) > MAX_STDIN:
        return _entrada_invalida()
    try:
        datos = json.loads(texto)
    except Exception:
        return _entrada_invalida()
    return buscar(datos)
