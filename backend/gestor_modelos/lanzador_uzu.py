"""Cómo arranca uzu (CLI `mirai`) dentro del gestor y en la prueba de humo.

uzu (github.com/trymirai/uzu, MIT) sirve los checkpoints de Mirai con una API compatible con la de OpenAI.
Decisiones que no son obvias, comprobadas con el binario 0.7.11:

  · `HOME` no basta: uzu pide su carpeta a Foundation (`NSHomeDirectory`), que ignora `$HOME`. Sin
    `CFFIXED_USER_HOME` escribe `~/.cache/mirai` en el HOME real.
  · Entorno cerrado (`env -i`): uzu activa proveedores remotos si encuentra claves de API en el entorno.
  · Sin red saliente (`sandbox-exec`): en cada arranque envía datos del equipo al catálogo de Mirai. Solo se permite
    loopback; los pesos los descarga Brida y se leen de su instantánea.
  · `LOCAL_PATH` es su registro local: sirve cada subcarpeta REAL (no sigue enlaces) con el nombre de la carpeta y
    exige `encoding.json` con la plantilla de chat. Se publica `<servir>/<id>/<id>/` con enlaces a los archivos.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import urllib.request
from urllib.parse import urlparse

from . import cliente_github, motores, rutas

MOTOR = "uzu"
HOST_LOCAL = "127.0.0.1"
IDENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}\Z")
PLANTILLA = re.compile(r"[a-z0-9][a-z0-9.-]{0,63}\Z")
PERFIL_RED = (
    "(version 1)(allow default)(deny network-outbound)"
    '(allow network-outbound (remote ip "localhost:*"))'
)
SUBDIRS_SESION = {
    "TMPDIR": "tmp",
    "XDG_CACHE_HOME": "cache",
    "HF_HOME": "hf",
    "HF_HUB_CACHE": "hf/hub",
}
MAX_LATEST_JSON = 64 * 1024


def ultima_version(*, incluir_beta: bool = False, malos: set | None = None) -> dict:
    """Resuelve la CLI solo cuando el feed oficial anuncia una release estable con ambos artefactos y digest."""
    from . import motores

    registro = motores.registro()[MOTOR]
    origen = registro["origen"]
    patron = re.compile(origen["asset"])
    if incluir_beta:
        malos = motores.versiones_malas(MOTOR) if malos is None else malos
        return motores._ultima_fijada(MOTOR, registro, origen, patron, malos, True)

    repo = origen["repo"]
    etiqueta = cliente_github.ultima_etiqueta_release(repo)
    if not etiqueta:
        raise motores.SinMotor("uzu: GitHub no devolvió la release más reciente")
    release = motores._get_json(f"{cliente_github.API_GITHUB}repos/{repo}/releases/tags/{etiqueta}")
    if not isinstance(release, dict):
        raise motores.SinMotor("uzu: GitHub no devolvió los metadatos de la release")
    etiqueta = str(release.get("tag_name") or "")
    version = motores._sin_v(etiqueta)
    if (release.get("draft") or release.get("prerelease") or not motores.VERSION_ESTABLE.fullmatch(version)
            or not motores._version_del_canal(version, False)):
        raise motores.SinMotor("el canal latest.json de uzu no anuncia una versión estable")

    activos = release.get("assets") if isinstance(release.get("assets"), list) else []
    def unico(nombre: str) -> dict:
        encontrados = [a for a in activos if isinstance(a, dict) and a.get("name") == nombre]
        if len(encontrados) != 1:
            raise motores.SinMotor(f"uzu: la release no publica un único {nombre}")
        return encontrados[0]

    prefijo = f"https://github.com/{repo}/releases/download/{etiqueta}/"
    feed_asset = unico("latest.json")
    feed_hash = str(feed_asset.get("digest") or "").removeprefix("sha256:").lower()
    if (not motores.SHA256_HEX.fullmatch(feed_hash)
            or feed_asset.get("browser_download_url") != prefijo + "latest.json"):
        raise motores.SinMotor("uzu: latest.json no tiene una URL o SHA-256 publicados válidos")
    solicitud = urllib.request.Request(prefijo + "latest.json", headers={
        "Accept": "application/json", "User-Agent": "Mozilla/5.0 (compatible; RuntimeMetadata/1.0)"})
    with urllib.request.urlopen(solicitud, timeout=20) as respuesta:
        contenido = respuesta.read(MAX_LATEST_JSON + 1)
        url_final = getattr(respuesta, "geturl", lambda: solicitud.full_url)()
    destino_final = urlparse(url_final)
    if destino_final.scheme != "https" or destino_final.hostname not in (
            "github.com", "release-assets.githubusercontent.com"):
        raise motores.SinMotor("uzu: latest.json redirigió fuera de los servidores oficiales de GitHub")
    if len(contenido) > MAX_LATEST_JSON or hashlib.sha256(contenido).hexdigest() != feed_hash:
        raise motores.SinMotor("uzu: latest.json excede el límite o no coincide con su SHA-256 publicado")
    try:
        feed = json.loads(contenido)
        if not isinstance(feed, dict) or not isinstance(feed.get("version"), str):
            raise TypeError("formato de feed no válido")
        plataforma = feed["platforms"]["darwin-aarch64"]
        firma = base64.b64decode(plataforma["signature"], validate=True)
    except (ValueError, KeyError, TypeError):
        raise motores.SinMotor("uzu: latest.json no cumple el formato oficial para Apple Silicon") from None
    if (motores._sin_v(feed.get("version")) != version or not firma
            or not isinstance(plataforma.get("url"), str)):
        raise motores.SinMotor("uzu: la versión del feed no coincide con su release estable")

    nombre_app = f"mirai-{version}.app.tar.gz"
    app = unico(nombre_app)
    if (app.get("browser_download_url") != prefijo + nombre_app
            or plataforma["url"] != prefijo + nombre_app
            or not motores.SHA256_HEX.fullmatch(str(app.get("digest") or "").removeprefix("sha256:").lower())):
        raise motores.SinMotor("uzu: latest.json no coincide con el paquete firmado de Mirai.app")
    cli = [a for a in activos if isinstance(a, dict) and patron.fullmatch(a.get("name") or "")]
    if len(cli) != 1 or cli[0].get("browser_download_url") != prefijo + cli[0]["name"]:
        raise motores.SinMotor("uzu: la release de latest.json no publica un único tarball de CLI oficial")
    digest_cli = str(cli[0].get("digest") or "").removeprefix("sha256:").lower()
    if not motores.SHA256_HEX.fullmatch(digest_cli):
        raise motores.SinMotor("uzu: el tarball de CLI no publica un SHA-256 verificable")
    tam_cli = cli[0].get("size")
    if not isinstance(tam_cli, int) or not 0 < tam_cli <= (1 << 30):
        raise motores.SinMotor("uzu: el tamaño publicado del tarball de CLI no es válido")
    if malos is None:
        malos = motores.versiones_malas(MOTOR)   # lectura validada: ilegible o perdido => falla cerrado
    if motores._vetada(etiqueta, malos, MOTOR) or motores._vetada(version, malos, MOTOR):
        raise motores.SinMotor("uzu: latest.json anuncia una versión vetada tras un fallo de humo")
    verificada = motores.version_verificada(MOTOR) or motores.ultima_verificada_de(origen, registro["nombre"])
    if verificada and motores._clave_version(version) < motores._clave_version(verificada):
        raise motores.SinMotor("uzu: latest.json está por detrás de la última versión verificada")
    info = motores._info_asset(release, cli[0], version)
    return {**info, "canal": motores.CANAL_VERIFICADA, "verificada": verificada}


def entorno_servidor(home: str | None = None) -> dict[str, str]:
    """El entorno COMPLETO del proceso: nada heredado y todo lo que escribe uzu, dentro de `home`."""
    base = home or rutas.UZU_HOME
    if not motores.destino_instalable(base):
        raise RuntimeError("el almacenamiento de los datos de uzu no está disponible: nunca se cae a `~`")
    base = os.path.realpath(base)
    env = {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "LANG": "C.UTF-8",
        "HOME": base,
        "CFFIXED_USER_HOME": base,
        "HF_HUB_OFFLINE": "1",
    }
    os.makedirs(base, mode=0o700, exist_ok=True)
    for clave, sub in SUBDIRS_SESION.items():
        env[clave] = os.path.join(base, sub)
        os.makedirs(env[clave], mode=0o700, exist_ok=True)
    return env


def encerrado(env: dict[str, str], orden: list[str]) -> list[str]:
    """`orden` con ese entorno y solo ese, y sin más red que loopback. `env` y `sandbox-exec` hacen `exec`, así que
    el PID del gestor es el de uzu y la parada no cambia."""
    return [
        "/usr/bin/env",
        "-i",
        *(f"{k}={v}" for k, v in env.items()),
        "/usr/bin/sandbox-exec",
        "-p",
        PERFIL_RED,
        *orden,
    ]


def plantilla_de(ruta: str) -> str | None:
    """La plantilla de chat que le corresponde a un checkpoint por la familia de su repositorio (`motores.json`)."""
    repo = re.search(r"models--[^/]+--([^/]+)", ruta)
    nombre = repo.group(1) if repo else os.path.basename(ruta.rstrip("/"))
    for patron, plantilla in (motores.registro().get(MOTOR) or {}).get("plantillas", []):
        if re.match(patron, nombre):
            return plantilla
    return None


def _modelo_seguro(modelo: str) -> str:
    """Los pesos se LEEN; solo se admiten dentro del volumen de datos (o del aislamiento de pruebas)."""
    real = os.path.realpath(os.path.expanduser(modelo)) if modelo else ""
    raices = [rutas.NVME, rutas.NVME_PRUEBAS] + ([rutas.PRUEBA] if rutas.PRUEBA else [])
    dentro = any(
        real.startswith(os.path.realpath(raiz) + os.sep) for raiz in raices if raiz
    )
    if not dentro or not os.path.isfile(os.path.join(real, "config.json")):
        raise ValueError("el checkpoint de uzu debe ser una carpeta con config.json en el volumen de datos")
    return real


def publicar_modelo(ident: str, modelo: str, plantilla: str | None) -> str:
    """Rehace `<servir>/<id>/<id>/` (enlaces a cada archivo y `encoding.json`) y devuelve el `LOCAL_PATH`."""
    if not IDENT.fullmatch(ident):
        raise ValueError("el id del modelo no es un nombre seguro")
    registro_local = os.path.join(rutas.UZU_SERVE, ident)
    destino = os.path.join(registro_local, ident)
    for ruta in (registro_local, destino):
        if os.path.islink(ruta):  # `os.walk` entraría por él y retiraría lo que hay detrás
            os.unlink(ruta)
    for raiz, carpetas, archivos in os.walk(destino, topdown=False):
        for nombre in archivos + carpetas:
            ruta = os.path.join(raiz, nombre)
            if os.path.islink(ruta) or ruta == os.path.join(destino, "encoding.json"):
                os.unlink(ruta)
            else:
                os.rmdir(ruta)  # solo carpetas vacías: un archivo ajeno hace fallar, no se borra
    for raiz, _, archivos in os.walk(modelo):
        espejo = os.path.normpath(os.path.join(destino, os.path.relpath(raiz, modelo)))
        os.makedirs(espejo, mode=0o700, exist_ok=True)
        for nombre in archivos:
            os.symlink(os.path.join(raiz, nombre), os.path.join(espejo, nombre))
    codificacion = os.path.join(destino, "encoding.json")
    if not os.path.lexists(codificacion):
        if not plantilla or not PLANTILLA.fullmatch(plantilla):
            raise ValueError("uzu no tiene plantilla de chat para este checkpoint")
        with open(codificacion, "w", encoding="utf-8") as f:
            json.dump([{"name": plantilla, "type": "hanashi"}], f)
    return registro_local


def _binario(spec: dict) -> str:
    """El `--binario` explícito, el de la entrada (la vuelta a `anterior/` cambia justo ese) o el activo."""
    candidato = spec.get("binario_forzado") or spec.get("binario") or motores.binario_activo(MOTOR)
    ruta = os.path.realpath(os.path.expanduser(candidato or ""))
    if not os.path.isfile(ruta) or rutas.permiso_ruta(ruta, os.X_OK, archivo=True) != rutas.SI:
        raise RuntimeError("uzu no está instalado o su binario no es ejecutable")
    return ruta


def comando(spec: dict, ident: str, puerto: int) -> list[str]:
    """La orden de `mirai server` para una instancia del gestor: loopback, entorno cerrado e id del catálogo."""
    puerto = int(puerto)
    if not 1024 <= puerto <= 65535:
        raise ValueError("puerto fuera de rango")
    from .almacenamiento_config import inaccesible

    if inaccesible(rutas.UZU_ROOT):
        raise RuntimeError("los datos de uzu están en un almacenamiento que no responde: no se arranca")
    modelo = _modelo_seguro(str(spec.get("ruta") or ""))
    binario = _binario(spec)
    env = entorno_servidor()
    env["LOCAL_PATH"] = publicar_modelo(ident, modelo, spec.get("plantilla") or plantilla_de(modelo))
    return encerrado(env, [binario, "server", "--model", ident, "--host", HOST_LOCAL, "--port", str(puerto)])
