"""Reglas de las modalidades no conversacionales para el gestor de mcode-servidor.

Funciones puras, sin red ni procesos: las pruebas las ejecutan sin modelos. El gestor
las usa para admitir una carga (memoria), para sondear la salud de cada motor, para
enrutar peticiones que no son chat y para exigir consentimiento en la clonación.
"""

from __future__ import annotations

import json
import os
import re
from email.parser import BytesParser
from email.policy import HTTP
from urllib.parse import parse_qs, urlsplit

from . import almacenamiento_config, cantidades, rutas

# Memoria que debe seguir libre tras cargar una modalidad.
MARGEN_LIBRE_GIB = 16.0

# Catálogo propio de las modalidades de este Mac. No es el de mcode-catalogo (que se regenera desde los
# overrides y se sincroniza con los harnesses y el segundo equipo): aquí no hay sincronización.
CATALOGO_MODALIDADES = os.path.expanduser("~/.config/modelos-locales/modalidades.json")

_RE_VAR_ENTORNO = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)")
_BYTES_GIB = 2**30
_RUTA_SALUD = {"mlx-audio": "/v1/models", "lmstudio": "/v1/models", "uzu": "/v1/models",
               "acemusic": "/api/info"}
_CIFRAS_MEMORIA = re.compile(r"Pages (free|inactive|speculative|purgeable):\s+(\d+)\.")
_TAMANO_PAGINA = re.compile(r"page size of (\d+) bytes")

# Carpeta por defecto para las referencias de clonación de voz (la voz de uno propio).
REF_AUDIO_CARPETA_DEFECTO = "~/AI/generaciones"

# Ruta blanca por modalidad: solo estas rutas reenvía el proxy. Nada de POST/DELETE
# /v1/models (carga un modelo arbitrario del Hub) ni de rutas de otros motores.
RUTAS_POR_MODALIDAD: dict[str, frozenset[tuple[str, str]]] = {
    "asr": frozenset({("POST", "/v1/audio/transcriptions")}),
    "tts": frozenset({("POST", "/v1/audio/speech")}),
    "clonacion": frozenset({("POST", "/v1/audio/speech")}),
    "rerank": frozenset({("POST", "/v1/rerank")}),
    "traduccion": frozenset({("POST", "/v1/chat/completions")}),
    "codigo": frozenset({("POST", "/v1/chat/completions")}),
    "ocr": frozenset({("POST", "/v1/chat/completions")}),
    "vlm": frozenset({("POST", "/v1/chat/completions")}),
    # ACE Music: las rutas estáticas del servicio nativo de ACE Music para musica (iniciar canción, biblioteca
    # y estado del servicio). Las rutas por canción llevan su id en la path y esta lista es de rutas exactas.
    "musica": frozenset({("POST", "/release_task"), ("POST", "/query_result"), ("GET", "/v1/audio"),
                         ("POST", "/api/sessions"), ("GET", "/api/sessions"), ("GET", "/api/info")}),
}


def _variables_almacenamiento() -> dict[str, str]:
    """Variables derivadas de la configuración de almacenamiento de Brida (fuente única; nunca `rutas.env`)."""
    if rutas.aislado():
        return almacenamiento_config.rutas_entorno(rutas.NVME, raices={"nvme": rutas.NVME, "hf_hub": rutas.HF_HUB})
    derivadas = almacenamiento_config.rutas_entorno()
    if derivadas:
        return derivadas
    if not rutas.es_marcador_no_montado(rutas.NVME):
        return almacenamiento_config.rutas_entorno(rutas.NVME, raices={"nvme": rutas.NVME, "hf_hub": rutas.HF_HUB})
    return {}


def _expandir_texto(texto: str) -> str:
    """Expande `~` y `$VARS` priorizando la configuración de almacenamiento de Brida sobre el entorno."""
    vars_brida = _variables_almacenamiento()

    def _sustituir(m: re.Match[str]) -> str:
        clave = m.group(1) or m.group(2)
        if clave in vars_brida:
            return vars_brida[clave]
        if clave in os.environ:
            return os.environ[clave]
        return m.group(0)

    return os.path.expanduser(_RE_VAR_ENTORNO.sub(_sustituir, texto))


def _expandir(valor):
    """Expande `~` y `$VARS` (desde la configuración de Brida) de cada cadena del catálogo."""
    if isinstance(valor, str):
        return _expandir_texto(valor)
    if isinstance(valor, list):
        return [_expandir(v) for v in valor]
    if isinstance(valor, dict):
        return {k: _expandir(v) for k, v in valor.items()}
    return valor


def _opciones_de(ruta: str = CATALOGO_MODALIDADES) -> dict:
    """La clave reservada `_config` del catálogo (puertos protegidos, carpeta de ref_audio)."""
    try:
        with open(ruta, encoding="utf-8") as fh:
            datos = json.load(fh)
    except (OSError, ValueError):
        return {}
    if not isinstance(datos, dict):
        return {}
    config = datos.get("_config")
    return config if isinstance(config, dict) else {}


def puertos_protegidos(ruta: str = CATALOGO_MODALIDADES) -> frozenset:
    """Puertos cuyos servicios no se apagan para hacer sitio, si la persona los ha configurado. No hay ninguno por
    omisión: los puertos los reparte Brida, y uno fijo acaba protegiendo al modelo que caiga en él."""
    try:
        return frozenset(int(p) for p in _opciones_de(ruta).get("puertos_protegidos", []))
    except (TypeError, ValueError):
        return frozenset()


def ref_audio_carpeta(ruta: str = CATALOGO_MODALIDADES) -> str:
    """Carpeta permitida para las referencias de clonación de voz (ruta absoluta, normalizada)."""
    carpeta = _opciones_de(ruta).get("ref_audio_carpeta") or REF_AUDIO_CARPETA_DEFECTO
    return os.path.realpath(_expandir_texto(carpeta))


def leer_catalogo(ruta: str = CATALOGO_MODALIDADES) -> dict:
    """Entradas de modalidad de este Mac. Sin fichero, ninguna; un fichero roto se señala (ValueError).

    La clave `_config` de configuración no es una modalidad y se descarta. Las rutas
    (`~` y `$VARS` de la configuración de almacenamiento de Brida) se expanden al leer.
    """
    try:
        with open(ruta, encoding="utf-8") as fh:
            datos = json.load(fh)
    except FileNotFoundError:
        return {}
    except json.JSONDecodeError as e:
        raise ValueError(f"{ruta} no es JSON válido: {e}") from e
    if not isinstance(datos, dict):
        raise ValueError(f"{ruta} debe contener un objeto JSON con modelos")
    return {ident: _expandir(entrada) for ident, entrada in datos.items() if not ident.startswith("_")}


# Parámetros de consulta que nombran un archivo/ruta de disco. Solo se bloquean en rutas
# que sirven archivos locales (GET /v1/audio de la modalidad música): el gateway no debe
# reenviar un `path=` que el servidor usaría para leer el disco del Mac.
_PARAMS_ARCHIVO = frozenset({
    "path", "paths", "file", "files", "archivo", "archivos", "fichero", "ficheros",
    "ruta", "rutas", "carpeta", "carpetas", "directorio", "source", "origin",
    "dest", "destination", "output", "target", "salida",
})
_SUFIJOS_ARCHIVO = ("_path", "_file", "_ruta", "_carpeta", "_fichero", "_archivo", "_directorio",
                     "_salida", "_destino", "_origen", "_source")


def param_archivo_en(ruta: str) -> str | None:
    """Nombre del parámetro de consulta que nombra un archivo (o None si no hay ninguno)."""
    for nombre in parse_qs(urlsplit(ruta).query):
        n = nombre.lower()
        if n in _PARAMS_ARCHIVO or any(n.endswith(s) for s in _SUFIJOS_ARCHIVO):
            return nombre
    return None


def ruta_permitida(modalidad: str | None, metodo: str, ruta: str) -> bool:
    """¿La ruta es de la lista blanca de `modalidad` (método incluido)? Sin modalidad, ninguna."""
    if not modalidad:
        return False
    permitidas = RUTAS_POR_MODALIDAD.get(modalidad)
    if not permitidas:
        return False
    path = urlsplit(ruta).path.rstrip("/")
    return (metodo.upper(), path) in permitidas


def solo_chat(catalogo: dict) -> dict:
    """El catálogo sin las modalidades: lo que se anuncia como modelo de chat en /v1/models."""
    return {ident: entrada for ident, entrada in catalogo.items() if not entrada.get("modalidad")}


def disponible_gib(vm_stat: str) -> float | None:
    """Memoria disponible en GiB: libres + inactivas + especulativas + purgables de vm_stat."""
    tamano = _TAMANO_PAGINA.search(vm_stat)
    if not tamano:
        return None
    paginas = {nombre: int(cifra) for nombre, cifra in _CIFRAS_MEMORIA.findall(vm_stat)}
    if not paginas:
        return None
    return sum(paginas.values()) * int(tamano.group(1)) / _BYTES_GIB


def cabe_con_margen(disponible: float, pedido: float, margen: float = MARGEN_LIBRE_GIB) -> bool:
    """¿Quedan `margen` GiB disponibles después de cargar `pedido` GiB?"""
    return disponible - pedido >= margen


def admision_modalidad(disponible: float | None, pedido: float | None) -> tuple[bool, str]:
    """(admitida, motivo). Sin medida fiable o sin tamaño declarado, no se carga."""
    if disponible is None:
        return False, "no se puede medir la memoria disponible, así que no se carga el modelo"
    if pedido is None:
        return False, "el catálogo no declara cuánta memoria pide la modalidad (pesos_gib)"
    if not cabe_con_margen(disponible, pedido):
        quedan = disponible - pedido
        return False, (f"quedarían {cantidades.memoria(quedan)} disponibles tras cargar y se exigen "
                       f"{cantidades.cifra(MARGEN_LIBRE_GIB)}; espero a que se libere memoria")
    return True, ""


def sin_protegidos(activos: list[tuple], puertos: frozenset | None = None) -> list[tuple]:
    """Quita de una lista (ident, servicio, puerto) los servicios protegidos."""
    puertos = puertos if puertos is not None else puertos_protegidos()
    return [activo for activo in activos if activo[2] not in puertos]


def ruta_salud(motor: str | None) -> str:
    """La ruta que demuestra que el motor atiende peticiones."""
    return _RUTA_SALUD.get(motor or "", "/health")


def url_de_reenvio(puerto: int, ruta: str) -> str:
    return f"http://127.0.0.1:{puerto}{ruta}"


def es_formulario(content_type: str) -> bool:
    return content_type.startswith("multipart/form-data")


def campos_de_formulario(content_type: str, cuerpo: bytes) -> list[tuple[str, bytes]] | None:
    """(nombre, contenido) de cada campo de un `multipart/form-data`. `None` si no hay una sola forma de leerlo: sin partes,
    mal cerrado, con algo fuera de ellas, con partes anidadas o con un campo sin nombre o con dos."""
    cabecera = b"Content-Type: " + content_type.encode() + b"\r\n\r\n"
    campos = []
    try:
        formulario = BytesParser(policy=HTTP).parsebytes(cabecera + cuerpo)
        for parte in formulario.iter_parts():
            contenido = parte.get_payload(decode=True)
            cabeceras = parte.get_all("content-disposition", [])
            if contenido is None or parte.defects or len(cabeceras) != 1:
                return None
            nombre = cabeceras[0].params.get("name")
            # El analizador se queda con el primero de dos parámetros iguales y lo anota; un motor puede usar el otro.
            if not nombre or any("duplicate" in str(defecto) for defecto in cabeceras[0].defects):
                return None
            campos.append((nombre, contenido))
    except (ValueError, AttributeError, TypeError, LookupError):
        return None
    frontera = formulario.get_boundary()
    if not campos or formulario.defects or not frontera or len(formulario.get_all("content-type")) != 1 or \
            formulario["content-type"].defects:
        return None
    # Cada separador va en su línea y no hay nada antes del primero ni, salvo saltos de línea, después del último: otro
    # analizador ve las mismas partes.
    delimitador = b"--" + frontera.encode()
    enteros = re.findall(rb"(?:\A|\r\n)" + re.escape(delimitador) + rb"(?=\r\n|--(?:\r\n)*\Z)", cuerpo)
    return campos if cuerpo.startswith(delimitador) and len(enteros) == cuerpo.count(delimitador) == len(campos) + 1 else None


def modelo_de_peticion(ruta: str, content_type: str, cuerpo: bytes) -> str | None:
    """El `model` de una petición: en el cuerpo (JSON o multipart) o, sin cuerpo, en la consulta."""
    if not cuerpo:
        valores = parse_qs(urlsplit(ruta).query).get("model")
        return valores[0] if valores else None
    if es_formulario(content_type):
        modelos = [valor for nombre, valor in campos_de_formulario(content_type, cuerpo) or () if nombre == "model"]
        # Con varios campos `model`, el servidor de la modalidad podría leer otro que el comprobado
        # contra el catálogo: sin uno solo no hay destino.
        if len(modelos) != 1:
            return None
        try:
            modelo = modelos[0].decode("utf-8").strip()
        except UnicodeDecodeError:
            return None
        return modelo or None
    try:
        datos = json.loads(cuerpo)
    except ValueError:
        return None
    modelo = datos.get("model") if isinstance(datos, dict) else None
    return modelo if isinstance(modelo, str) and modelo else None


def _ref_audio_fuera(ref: str, carpeta: str) -> str | None:
    """Razón si `ref` cae fuera de `carpeta` (normalizada); None si entra."""
    try:
        ref_norm = os.path.realpath(_expandir_texto(ref))
        carpeta_norm = os.path.realpath(_expandir_texto(carpeta))
    except (OSError, ValueError):
        return f"ref_audio no es una ruta legible: {ref}"
    if ref_norm != carpeta_norm and not ref_norm.startswith(carpeta_norm + os.sep):
        return f"ref_audio fuera de la carpeta permitida ({carpeta_norm}): {ref}"
    return None


CUERPO_NO_JSON = "el cuerpo de /audio/speech debe ser un objeto JSON"


def validar_clonacion(ruta: str, cuerpo: bytes, carpeta_ref: str | None = None) -> str | None:
    """Motivo de rechazo de una clonación sin consentimiento confirmado, o None si puede seguir.

    La referencia de audio (`ref_audio`) se normaliza y siempre debe caer dentro de la
    carpeta permitida (`carpeta_ref`, por defecto de la configuración); la ruta se compara
    con la barra final sin importar.
    """
    if not urlsplit(ruta).path.rstrip("/").endswith("/audio/speech"):
        return None
    # Solo un objeto JSON se puede validar: otro cuerpo (un multipart con `ref_audio`, por ejemplo)
    # se saltaría la carpeta permitida y el consentimiento.
    try:
        datos = json.loads(cuerpo)
    except ValueError:
        return CUERPO_NO_JSON
    if not isinstance(datos, dict):
        return CUERPO_NO_JSON
    if not datos.get("ref_audio"):
        return None
    ref = datos["ref_audio"]
    if not isinstance(ref, str) or not ref.strip():
        return "ref_audio debe ser una ruta legible"
    carpeta = carpeta_ref or ref_audio_carpeta()
    motivo = _ref_audio_fuera(ref, carpeta)
    if motivo:
        return motivo
    if datos.get("consentimiento_confirmado") is True:
        return None
    return ("clonación de voz sin consentimiento confirmado: envía «consentimiento_confirmado»: true "
            "solo con la voz propia o autorizada")


def comando_mlx_audio(python: str, puerto: int) -> list[str]:
    return rutas.orden_python("mlx_audio.server", "--host", "127.0.0.1", "--port", str(puerto),
                              interprete=python)


def comando_mlx_vlm(python: str, modelo: str, puerto: int) -> list[str]:
    return rutas.orden_python("mlx_vlm.server", "--host", "127.0.0.1", "--port", str(puerto),
                              "--model", modelo, interprete=python)


def adaptador_mistral_embed() -> str:
    return os.path.join(os.path.dirname(os.path.realpath(__file__)), "adaptador_mistral_embed.py")


def comando_mistral_embed(
    binario: str,
    modelo: str,
    puerto: int,
    *,
    ident: str = "mistral-multimodal-embed-1b",
    variante: str = "auto",
    raices: list[str] | None = None,
    sandbox: str | None = None,
    interprete: str | None = None,
    reposo_s: int = 0,
) -> list[str]:
    """Orden del adaptador loopback de Mistral Multimodal Embed para mcode-servidor."""
    import sys
    py = interprete or sys.executable
    orden = [
        py, adaptador_mistral_embed(),
        "--puerto", str(int(puerto)),
        "--binario", binario,
        "--id", ident,
        "--modelo", modelo,
        "--variante", variante,
    ]
    if raices:
        orden += ["--raices", os.pathsep.join(str(r) for r in raices if r)]
    if sandbox:
        orden += ["--sandbox", sandbox]
    if reposo_s:
        orden += ["--reposo", str(reposo_s)]
    return orden


def comando_acestep(python: str, script: str, puerto: int) -> list[str]:
    return [python, script, "--host", "127.0.0.1", "--port", str(puerto)]
