"""Cliente de Civitai del gestor: versiones, validación de archivos, destino y descarga verificada.

Solo biblioteca estándar. La clave va únicamente en `Authorization: Bearer` y solo hacia `civitai.com`: el
manejador de redirecciones común (`hf.RedireccionSegura`) la elimina cuando Civitai redirige (307) al
almacenamiento prefirmado. Nunca se usa `?token=` (filtraría la clave a registros y cachés).

Fuentes (comprobadas): developer.civitai.com/site/reference/model-versions.md y models.md; validación de
clave: `GET /api/v1/me` está documentado en developer.civitai.com/site/reference/users.md («Get the
current user», exige token; 401 si falta, es mala o está revocada).
"""
from __future__ import annotations

import hashlib
import http.client
import math
import os
import re
import time
import unicodedata
import urllib.parse

from . import cantidades, hf, rutas, util
from .hf import Cancelado, ErrorIntegridad, ErrorRemoto

BASE = "https://civitai.com/api/v1"
HOSTS_AUTH = {"civitai.com", "www.civitai.com"}    # únicos destinos que reciben la clave (las pruebas lo cambian)
_LOOPBACK = {"127.0.0.1", "localhost", "::1"}
BLOQUE = 1024 * 1024
FORMATOS_OK = {"safetensor": "safetensors", "gguf": "gguf"}
# Techo absoluto de un archivo de Civitai. Un CDN que responda sin `Content-Length` (o que mienta) no
# puede llenar el volumen de datos antes de comprobar el SHA-256: ningún modelo de Civitai llega a
# este tamaño, y el llamante puede bajarlo con `max_bytes`.
TOPE_BYTES = 64 * 1024 ** 3
TOPE_SIZE_KB = TOPE_BYTES // 1024
# Margen para el tamaño publicado por Civitai (`sizeKB` es aproximado): 5 % más 1 MiB, como en `motores`.
MARGEN_RELATIVO, MARGEN_FIJO = 1.05, 1 << 20


def _json_api(url: str, token: str | None, max_bytes: int = 64 * 1024 * 1024, *, timeout: float = 30.0,
              max_reintentos: int = hf.REINTENTOS) -> dict:
    """Consulta de la API de Civitai: la clave solo se envía a los hosts de `HOSTS_AUTH`."""
    return hf.json_get(url, token, "Civitai", max_bytes, HOSTS_AUTH, timeout=timeout, max_reintentos=max_reintentos)

CARPETAS = {
    "Checkpoint": "checkpoints",
    "LORA": "loras", "LoCon": "loras", "DoRA": "loras",
    "VAE": "vae",
    "TextualInversion": "embeddings",
    "Controlnet": "controlnet",
    "Upscaler": "upscale_models",
    "UNet": "diffusion_models",
    "TextEncoder": "text_encoders",
    "CLIPVision": "clip_vision",
}


class ErrorCivitai(ErrorRemoto):
    pass


def _entero_positivo(valor, que: str) -> int:
    if isinstance(valor, bool) or not isinstance(valor, int) or valor <= 0:
        raise ValueError(f"el identificador de {que} debe ser un entero positivo")
    return valor


def version(id: int, token: str | None = None) -> dict:
    """`GET /api/v1/model-versions/{id}`: baseModel, trainedWords, files[], model.type, downloadUrl…"""
    datos = _json_api(f"{BASE}/model-versions/{_entero_positivo(id, 'la versión')}", token)
    if not isinstance(datos, dict) or "id" not in datos:
        raise ErrorCivitai("Civitai devolvió una versión con formato inesperado")
    return datos


def modelo(id: int, token: str | None = None) -> dict:
    """`GET /api/v1/models/{id}`: el modelo con sus `modelVersions[]` y la licencia (allowCommercialUse…)."""
    datos = _json_api(f"{BASE}/models/{_entero_positivo(id, 'el modelo')}", token)
    if not isinstance(datos, dict) or "id" not in datos:
        raise ErrorCivitai("Civitai devolvió un modelo con formato inesperado")
    return datos


def me(token: str, *, timeout: float = 30.0, max_reintentos: int = hf.REINTENTOS) -> dict:
    """Valida una clave con `GET /api/v1/me`: `{"usuario", "id", "estado", "nivel"}`; `ValueError` si la rechaza.
    `timeout` y `max_reintentos` acotan la petición (`cuenta comprobar` hace un único intento corto)."""
    if hf.validar_token(token) is None:
        raise ValueError("falta la clave de Civitai")
    try:
        datos = _json_api(f"{BASE}/me", token, 1_000_000, timeout=timeout, max_reintentos=max_reintentos)
    except hf.AccesoDenegado as e:
        if e.codigo == 401:
            raise ValueError("la clave de Civitai no es válida, está revocada o ha caducado") from None
        raise
    usuario = datos.get("username") if isinstance(datos, dict) else None
    if not usuario:
        raise ErrorCivitai("Civitai no devolvió el nombre de usuario de esa clave")
    return {"usuario": usuario, "id": datos.get("id"), "estado": datos.get("status"), "nivel": datos.get("tier")}


_api_version, _api_modelo = version, modelo      # `descargar` tiene parámetros con esos nombres


def _hash(archivo: dict, nombre: str) -> str | None:
    for k, v in (archivo.get("hashes") or {}).items():
        if k.upper() == nombre and isinstance(v, str) and v.strip():
            return v.strip()
    return None


def elegir_archivo(version: dict, archivo_id: int | None = None) -> dict:
    """El archivo `primary` (o el pedido por id) si es seguro; `ValueError` en español si no lo es.

    Exige formato SafeTensor o GGUF (nunca pickle), `pickleScanResult` y `virusScanResult` = `Success` y un SHA-256
    publicado. Devuelve una copia del archivo con `sha256` (minúsculas) y `formato` («safetensors» o «gguf») añadidos."""
    archivos = [f for f in (version.get("files") or []) if isinstance(f, dict)]
    if archivo_id is not None:
        elegido = next((f for f in archivos if f.get("id") == archivo_id), None)
        if elegido is None:
            raise ValueError(f"la versión no tiene ningún archivo con id {archivo_id}")
    else:
        elegido = next((f for f in archivos if f.get("primary")), None) \
            or next((f for f in archivos if f.get("type") in ("Model", "Pruned Model")), None)
        if elegido is None:
            raise ValueError("la versión no tiene ningún archivo de modelo descargable")
    nombre = elegido.get("name") or f"id {elegido.get('id')}"
    formato_crudo = str((elegido.get("metadata") or {}).get("format") or "")
    formato = FORMATOS_OK.get(formato_crudo.lower())
    if formato is None:
        raise ValueError(f"«{nombre}» tiene formato «{formato_crudo or 'desconocido'}»: solo se admiten SafeTensor y "
                         "GGUF (los formatos con pickle pueden ejecutar código)")
    for campo, que in (("pickleScanResult", "escaneo de pickle"), ("virusScanResult", "escaneo de virus")):
        if elegido.get(campo) != "Success":
            raise ValueError(f"«{nombre}» no pasa el {que} de Civitai (resultado: {elegido.get(campo)!r}): no se descarga")
    sha = _hash(elegido, "SHA256")
    if not sha or not re.fullmatch(r"[0-9A-Fa-f]{64}", sha):
        raise ValueError(f"«{nombre}» no publica una huella válida: sin ella no se instala nada")
    return {**elegido, "sha256": sha.lower(), "formato": formato}


def carpeta_de_tipo(tipo: str) -> str:
    try:
        return CARPETAS[tipo]
    except (KeyError, TypeError):
        raise ValueError(f"el tipo «{tipo}» no es un modelo de imagen: solo se admiten "
                         f"{', '.join(sorted(CARPETAS))}") from None


_EXTENSIONES_CONOCIDAS = (".safetensors", ".sft", ".gguf", ".ckpt", ".pt", ".pth", ".bin", ".pkl")


def _sanear(texto: str | None, defecto: str, maximo: int = 100) -> str:
    """Un único componente de ruta seguro: sin `/`, `\\`, `..`, caracteres de control ni nombres ocultos."""
    t = unicodedata.normalize("NFC", str(texto or ""))
    t = "".join(" " if unicodedata.category(c).startswith("C") else c for c in t)
    t = re.sub(r'[<>:"/\\|?*]', "_", t)
    t = re.sub(r"\.{2,}", ".", t)
    t = re.sub(r"\s+", " ", t).strip(" .")
    return (t[:maximo].strip(" .") or defecto)


def destino(version: dict, archivo: dict, tipo: str) -> str:
    """`<IMAGEN>/<carpeta por tipo>/<baseModel saneado>/<nombre saneado>` con extensión `.safetensors` o `.gguf`."""
    carpeta = carpeta_de_tipo(tipo)
    formato = archivo.get("formato") or FORMATOS_OK.get(str((archivo.get("metadata") or {}).get("format") or "").lower())
    if formato not in ("safetensors", "gguf"):
        raise ValueError("el archivo no es SafeTensor ni GGUF")
    extension = ".gguf" if formato == "gguf" else ".safetensors"
    crudo = str(archivo.get("name") or "")
    for ext in _EXTENSIONES_CONOCIDAS:
        if crudo.lower().endswith(ext):
            crudo = crudo[: -len(ext)]
            break
    nombre = _sanear(crudo, f"modelo-{version.get('id', 'sin-id')}", 100) + extension
    base = _sanear(version.get("baseModel"), "otros", 60)
    ruta = os.path.join(rutas.IMAGEN, carpeta, base, nombre)
    if os.path.commonpath([os.path.abspath(ruta), os.path.abspath(rutas.IMAGEN)]) != os.path.abspath(rutas.IMAGEN):
        raise ValueError("el nombre del archivo sale de la carpeta de imágenes")
    return ruta


def ficha(version: dict | None, archivo: dict | None = None, modelo: dict | None = None, *, sha256: str | None = None,
          url: str | None = None) -> dict:
    """Contenido de `<archivo>.civitai.json`: procedencia, palabras clave y licencia. Nunca lleva la clave."""
    version = version or {}
    mod_version = version.get("model") or {}
    modelo = modelo or {}
    id_modelo = version.get("modelId") or modelo.get("id")
    id_version = version.get("id")
    if id_version is None and url:
        m = re.search(r"/api/download/models/(\d+)", url)
        id_version = int(m.group(1)) if m else None
    pagina = None
    if id_modelo and id_version:
        pagina = f"https://civitai.com/models/{id_modelo}?modelVersionId={id_version}"
    elif id_modelo:
        pagina = f"https://civitai.com/models/{id_modelo}"
    licencia = {c: modelo.get(c) if c in modelo else mod_version.get(c)
                for c in ("allowNoCredit", "allowCommercialUse", "allowDerivatives")}
    return {
        "origen": "civitai",
        "modelo_id": id_modelo,
        "version_id": id_version,
        "nombre": mod_version.get("name") or modelo.get("name"),
        "version_nombre": version.get("name"),
        "tipo": mod_version.get("type") or modelo.get("type"),
        "baseModel": version.get("baseModel"),
        "trainedWords": list(version.get("trainedWords") or []),
        "licencia": licencia,
        "archivo": (archivo or {}).get("name"),
        "formato": (archivo or {}).get("formato"),
        "sha256": (sha256 or (archivo or {}).get("sha256") or "").lower() or None,
        "url": pagina,
        "descargado": time.strftime("%F %T"),
        # Aditivo: las marcas del modelo, para las exclusiones fijas de `generar` (menores siempre; persona real
        # nunca en contenido sexual). Sin dato, null.
        **{marca: (modelo.get(marca) if marca in modelo else mod_version.get(marca)) for marca in ("minor", "poi", "nsfw")},
    }


def exige_cuenta(url: str, abrir=None) -> bool | None:
    """¿Pide Civitai iniciar sesión para descargar este archivo? Una petición SIN credencial y sin seguir la redirección
    (no descarga nada): 307/302/200 = se puede de forma anónima; 401/403 = el autor exige cuenta. None si no se sabe.
    Lo usa `planificar` cuando no hay cuenta vinculada, para decir `requiere_cuenta` antes de encolar una descarga
    que fallaría (prueba real: Remacri y una LoRA respondían 401 sin cuenta)."""
    u = urllib.parse.urlsplit(url)
    if u.scheme != "https" or (u.hostname or "") not in HOSTS_AUTH:
        return None

    class _SinRedireccion(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k):
            return None
    req = urllib.request.Request(url, headers={"User-Agent": "gestor-modelos-local"})
    try:
        with (abrir or urllib.request.build_opener(_SinRedireccion).open)(req, timeout=20) as r:
            return False if r.status in (200, 301, 302, 303, 307, 308) else None
    except urllib.error.HTTPError as e:
        if e.code in (301, 302, 303, 307, 308):
            return False
        return True if e.code in (401, 403) else None
    except Exception:   # noqa: BLE001  (sin red o respuesta rara: no se sabe; la descarga lo dirá)
        return None


def _esquema_valido(url: str) -> bool:
    u = urllib.parse.urlsplit(url)
    return u.scheme == "https" or (u.scheme == "http" and (u.hostname or "") in _LOOPBACK)


def _destino_seguro(destino: str) -> str:
    destino = os.path.abspath(destino)
    raiz = os.path.abspath(rutas.IMAGEN)
    if os.path.commonpath([destino, raiz]) != raiz or destino == raiz:
        raise ValueError("el destino debe estar dentro de la carpeta de imágenes de la raíz de datos")
    return destino


def _hash_de(ruta: str) -> str:
    return hf.sha256_archivo(ruta, BLOQUE)


def _rango(cabecera: str | None) -> tuple[int, int, int | None] | None:
    m = re.fullmatch(r"\s*bytes (\d+)-(\d+)/(\d+|\*)\s*", cabecera or "")
    if not m:
        return None
    return int(m.group(1)), int(m.group(2)), (None if m.group(3) == "*" else int(m.group(3)))


def _tamano_declarado(archivo: dict | None) -> int | None:
    """Bytes declarados por Civitai; las fracciones se redondean hacia arriba a KiB enteros."""
    if not archivo or "sizeKB" not in archivo or archivo["sizeKB"] is None:
        return None
    valor = archivo["sizeKB"]
    mensaje = f"sizeKB de Civitai debe ser un tamaño positivo de hasta {cantidades.disco(TOPE_SIZE_KB * 1024)}"
    if isinstance(valor, bool):
        raise ValueError(mensaje)
    if isinstance(valor, int):
        kib = valor
    elif isinstance(valor, float) and math.isfinite(valor):
        # Civitai publica tamaños fraccionarios; redondear hacia arriba los convierte
        # a KiB enteros sin subestimar el tamaño. El rango precede a math.ceil para
        # que los infinitos y valores extremos fallen con un mensaje estable.
        if valor <= 0 or valor > TOPE_SIZE_KB:
            raise ValueError(mensaje)
        kib = math.ceil(valor)
    else:
        raise ValueError(mensaje)
    if kib <= 0 or kib > TOPE_SIZE_KB:
        raise ValueError(mensaje)
    return kib * 1024


def _limite_bytes(max_bytes: int | None, archivo: dict | None) -> int:
    """Tope de la descarga: el pedido por el llamante o `TOPE_BYTES`, recortado por el tamaño publicado.

    `sizeKB` de Civitai es aproximado, así que se le da el mismo margen que `motores` (5 % más 1 MiB).
    El tope explícito del llamante no lleva margen: es el que se le prometió."""
    if max_bytes is None:
        limite = TOPE_BYTES
    elif isinstance(max_bytes, bool) or not isinstance(max_bytes, int) or max_bytes <= 0:
        raise ValueError("el tope de bytes de la descarga debe ser un entero positivo")
    else:
        limite = max_bytes
    declarado = _tamano_declarado(archivo)
    if declarado is not None:
        limite = min(limite, int(declarado * MARGEN_RELATIVO) + MARGEN_FIJO)
    return limite


def descargar(url: str, destino: str, sha256: str, token: str | None = None, al_progreso=None, *,
              version: dict | None = None, archivo: dict | None = None, modelo: dict | None = None,
              max_bytes: int | None = None, comprobar=None) -> str:
    """Descarga `url` a `destino + ".part"` con reanudación (`Range`), verifica el SHA-256 y renombra atómicamente.

    - La clave solo se envía si el host de `url` es de `HOSTS_AUTH` (civitai.com) y nunca a un host redirigido.
    - Si el SHA-256 no coincide se borra únicamente su `.part` y se lanza `ErrorIntegridad`.
    - `al_progreso(bytes, total)` se llama durante la descarga; si devuelve True se cancela (`Cancelado`) y el
      `.part` queda para reanudar.
    - La descarga se corta con `ErrorCivitai` si supera el tope de bytes (`max_bytes`, el tamaño publicado en
      `archivo["sizeKB"]` o `TOPE_BYTES`), también si el servidor no manda `Content-Length` o manda una longitud
      que no cumple: el `.part` se borra en vez de llenar el volumen. Así un CDN que engaña no llena el disco
      antes de que se compruebe el SHA-256. Un `max_bytes` que no sea un entero positivo es un `ValueError`.
    - `comprobar(ruta)` es una exigencia más del llamante antes de renombrar y escribir la ficha: si lanza, se borra
      el `.part`; un `destino` que ya existía no se borra.
    - Escribe `<destino>.civitai.json` (ver `ficha`). Si no se pasan `version`, `archivo` y `modelo` (extras
      opcionales) los consulta a la API de Civitai a partir del id de la URL, sin que un fallo afecte al archivo.
    Si `destino` ya existe con el mismo SHA-256 lo devuelve sin descargar; si es distinto, lo respeta y falla."""
    rutas.exigir_nvme()
    esperado = (sha256 or "").strip().lower()
    if not re.fullmatch(r"[0-9a-f]{64}", esperado):
        raise ValueError("falta una huella válida: sin ella no se descarga")
    limite = _limite_bytes(max_bytes, archivo)
    if not _esquema_valido(url):
        raise ValueError("la URL de descarga debe ser https")
    destino = _destino_seguro(destino)
    host = (urllib.parse.urlsplit(url).hostname or "").lower()
    token = hf.validar_token(token)
    clave = token if host in HOSTS_AUTH else None        # a cualquier otro host la clave no se envía
    carpeta = os.path.dirname(destino)
    # La raíz de imágenes es de confianza (vive en la biblioteca y la crea el gestor): si aún no existe, se crea
    # primero; si no, el recorrido de abajo subiría hasta un antepasado fuera de ella y rechazaría el destino.
    rutas.exigir_nvme()
    os.makedirs(rutas.IMAGEN, exist_ok=True)
    existente = carpeta
    while not os.path.lexists(existente):               # el ancestro que ya existe no puede escapar por un symlink
        existente = os.path.dirname(existente)
    real_raiz = os.path.realpath(rutas.IMAGEN)
    if os.path.commonpath([os.path.realpath(existente), real_raiz]) != real_raiz:
        raise ValueError("el destino resuelve fuera de la carpeta de imágenes")
    os.makedirs(carpeta, exist_ok=True)
    if os.path.lexists(destino):
        if _hash_de(destino) == esperado:
            if comprobar:
                comprobar(destino)
            _escribir_ficha(destino, version, archivo, modelo, esperado, url, clave)
            return destino
        raise ValueError(f"ya existe un archivo distinto en {os.path.basename(destino)}; no lo piso")
    parte = destino + ".part"
    with util.cerrojo(parte + ".lock", no_bloqueante=True, plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            raise ErrorCivitai("otra descarga está escribiendo ese mismo archivo") from None
        with open(parte, "ab+") as f:
            try:
                _transferir(url, f, parte, esperado, clave, al_progreso, limite)
                if comprobar:
                    try:
                        comprobar(parte)
                    except Exception:
                        if not rutas.inaccesible(parte):   # con la raíz caída no se borra
                            os.unlink(parte)
                        raise
            finally:
                try:
                    # Con la raíz caída no se toca el volumen: un stat sobre un montaje que no responde no volvería.
                    if not rutas.inaccesible(parte) and os.path.getsize(parte) == 0:   # un .part vacío no sirve para reanudar
                        os.unlink(parte)
                except OSError:
                    pass                                       # ya borrado (p. ej. por un fallo de integridad)
    os.replace(parte, destino)
    _escribir_ficha(destino, version, archivo, modelo, esperado, url, clave)
    return destino


def _descartar_parcial(f, parte: str, mensaje: str) -> ErrorCivitai:
    """Borra lo descargado (un sobrepaso no sirve ni para reanudar) y devuelve el error para lanzarlo.
    Con la raíz caída no se toca el volumen: lo que quede se limpia en la pasada siguiente."""
    if not rutas.inaccesible(parte):
        try:
            f.truncate(0)
        except OSError:
            pass
        try:
            os.unlink(parte)
        except OSError:
            pass
    return ErrorCivitai(mensaje)


def _transferir(url: str, f, parte: str, esperado: str, clave: str | None, al_progreso,
                limite: int = TOPE_BYTES) -> None:
    """Llena el `.part` abierto (reanudando si ya tenía datos) y comprueba el SHA-256 al final.

    `limite` es el tope de bytes de la descarga: al superarlo (o al recibir más de lo que el servidor
    anunció) se corta y se borra el `.part`, sin dejar un archivo parcial que engañe a una reanudación."""
    for intento in (1, 2):
        f.seek(0, os.SEEK_END)
        previo = f.tell()
        if previo > limite:
            raise _descartar_parcial(f, parte, f"lo descargado antes supera el tope de {limite} bytes; "
                                               "se borró para volver a empezar")
        h = hashlib.sha256()
        if previo:
            f.seek(0)
            for bloque in iter(lambda: f.read(BLOQUE), b""):
                h.update(bloque)
        cabeceras = {"Range": f"bytes={previo}-"} if previo else {}
        resp = hf.abrir(url, token=clave, cabeceras=cabeceras, servicio="Civitai", timeout=60, errores_ok=(416,), hosts_autorizados=HOSTS_AUTH)
        try:
            estado = resp.status if hasattr(resp, "status") else resp.code
            if estado == 416:                            # el rango pedido ya no tiene sentido
                m = re.search(r"\*/(\d+)", resp.headers.get("Content-Range") or "")
                if m and int(m.group(1)) == previo and h.hexdigest() == esperado:
                    return                               # el .part ya estaba completo y correcto
                f.truncate(0)
                if intento == 2:
                    raise ErrorCivitai("Civitai rechaza reanudar la descarga; vuelve a intentarlo")
                continue
            tipo = (resp.headers.get("Content-Type") or "").lower()
            if "text/html" in tipo or "application/json" in tipo:
                raise ErrorCivitai("Civitai devolvió una página en vez del archivo: falta la clave o el modelo exige "
                                   "iniciar sesión o es de acceso anticipado")
            if estado == 206:
                rango = _rango(resp.headers.get("Content-Range"))
                if rango is None or rango[0] != previo:
                    f.truncate(0)
                    if intento == 2:
                        raise ErrorCivitai("Civitai respondió con un rango incoherente al reanudar")
                    continue
                total = rango[2]
            else:                                        # 200: el servidor ignoró el rango o no había parte previa
                if previo:
                    f.truncate(0)
                    f.seek(0)
                    h = hashlib.sha256()
                    previo = 0
                largo = resp.headers.get("Content-Length")
                total = int(largo) if largo and largo.isdigit() else None
            if total is not None and total > limite:
                raise _descartar_parcial(f, parte, f"Civitai anuncia {total} bytes y el tope de la descarga es de "
                                                   f"{limite} bytes; no se descargó nada")
            hecho = previo
            f.seek(0, os.SEEK_END)
            ultimo = 0.0
            try:
                for bloque in iter(lambda: resp.read(BLOQUE), b""):
                    # Sin `Content-Length` (streaming) nada acota la lectura, y en un 206 el cliente no se corta
                    # por el total de `Content-Range`: se comprueba antes de escribir cada bloque para cortar al
                    # primer exceso sin llegar a tocar el disco, no después de llenar el volumen.
                    if hecho + len(bloque) > limite:
                        raise _descartar_parcial(f, parte, f"la descarga supera el tope de {limite} bytes; "
                                                           "se cortó y se borró lo descargado")
                    if total is not None and hecho + len(bloque) > total:
                        raise _descartar_parcial(f, parte, f"la descarga supera los {total} bytes que anunció "
                                                           "Civitai; se cortó y se borró lo descargado")
                    f.write(bloque)
                    h.update(bloque)
                    hecho += len(bloque)
                    ahora = time.monotonic()
                    if al_progreso and ahora - ultimo >= 0.5:
                        ultimo = ahora
                        if al_progreso(hecho, total):
                            f.flush()
                            raise Cancelado("descarga cancelada; lo ya descargado queda para reanudar")
            except (OSError, http.client.HTTPException) as e:
                f.flush()
                raise ErrorCivitai("la conexión con Civitai se cortó; lo ya descargado queda para reanudar "
                                   f"({type(e).__name__})") from None
            f.flush()
            os.fsync(f.fileno())
            if al_progreso:
                al_progreso(hecho, total)
            if total is not None and hecho != total:
                raise ErrorCivitai(f"descarga incompleta ({hecho} de {total} bytes); queda para reanudar")
            if h.hexdigest() != esperado:
                if not rutas.inaccesible(parte):   # con la raíz caída no se borra; se deja para la pasada siguiente
                    f.truncate(0)
                    try:
                        os.unlink(parte)
                    except OSError:
                        pass
                raise ErrorIntegridad("la huella del archivo descargado no coincide con la que publica Civitai; "
                                      "se borró lo descargado")
            return
        finally:
            resp.close()


def _metadatos(url: str, sha256: str, clave: str | None) -> tuple[dict | None, dict | None, dict | None]:
    """(versión, archivo, modelo) de Civitai para completar la ficha cuando el llamante no los dio. Es un extra:
    un fallo de red o de formato nunca descarta un archivo ya verificado, solo deja la ficha más pobre."""
    m = re.search(r"/api/download/models/(\d+)", url)
    if not m:
        return None, None, None
    try:
        v = _api_version(int(m.group(1)), clave)
    except (ErrorRemoto, ValueError):
        return None, None, None
    archivo = next(({**f, "formato": FORMATOS_OK.get(str((f.get("metadata") or {}).get("format") or "").lower())}
                    for f in v.get("files") or [] if isinstance(f, dict) and (_hash(f, "SHA256") or "").lower() == sha256), None)
    try:
        mod = _api_modelo(v["modelId"], clave) if isinstance(v.get("modelId"), int) else None
    except (ErrorRemoto, ValueError):
        mod = None
    return v, archivo, mod


def _escribir_ficha(destino: str, version, archivo, modelo, sha256: str, url: str, clave: str | None = None) -> None:
    ruta = destino + ".civitai.json"
    if version is None and not os.path.exists(ruta):
        version, archivo_api, modelo_api = _metadatos(url, sha256, clave)
        archivo, modelo = archivo or archivo_api, modelo or modelo_api
    elif version is None:
        return                                         # ya hay una ficha de una descarga anterior: no la empobrezco
    datos = ficha(version, archivo, modelo, sha256=sha256, url=url)
    util.guardar_json(ruta, datos, 0o644)
    from . import indice_instalados
    indice_instalados.anotar(ruta, datos)   # al momento en el índice de lo instalado (explorar no recorre la carpeta)
