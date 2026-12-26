"""Fixtures locales del humo semántico de motores.

Una fixture es una carpeta pequeña y versionada con un `manifest.json` que declara:

- `id`, `revision` (commit inmutable de 40 hex) y `modelo` (el identificador que el motor debe cargar);
- `tipo` y `salida` (qué se espera del humo: texto, imagen, audio o vídeo, con sus límites);
- `archivos`: cada archivo relativo con sus bytes y su SHA-256, comprobados antes de usarlo.

La raíz se resuelve sin rutas personales: `BRIDA_HUMO_FIXTURES` si está definida; en pruebas,
`$BRIDA_TMP/humo`; en el uso normal, `<raíz de datos>/humo`. La primera vez que el humo necesita una
fixture, `asegurar()` la descarga desde la allowlist con URL, revisión y SHA-256 fijados, o la genera si
es sintética, en una carpeta de paso que se publica con un rename atómico. Si la red falla, la fixture
queda ausente (el humo se aplaza con causa) y se reintenta en la siguiente comprobación de salud; una
fixture presente pero inválida falla cerrado y no se sobrescribe.

La allowlist es cerrada en cada salto de redirección (solo https del Hub y sus CDN oficiales); una
fixture preexistente se contrasta con la revisión y los SHA-256 del catálogo (si difiere, causa `pin`,
sin borrarla); y un EOF prematuro, `IncompleteRead`, conexión cortada o menos bytes que `Content-Length`
es transporte (`FixtureAusente`, reintentable, parcial limpio).

La descarga se serializa con un candado del sistema operativo adquirido en modo no bloqueante sobre un
archivo que se mantiene abierto mientras dura la descarga; su vida la garantiza el kernel, así que un
proceso que muere lo libera solo y no hace falta envejecer ningún `mtime`. Cada invocación libera
únicamente el candado que adquirió y **el archivo de candado no se borra nunca**: borrarlo mientras otra
invocación ya abrió ese inodo permitiría dos titulares a la vez. El catálogo fija solo modelos de texto
actuales (Qwen3.5, 2026) y declara la licencia de cada fixture.

CLI para provisionar una fixture (sin red y sin descargar nada):

    python3 -m gestor_modelos.humo_fixtures --crear rapid-chat <carpeta> \
        --revision <40 hex> --modelo humo-rapid --tipo texto
    python3 -m gestor_modelos.humo_fixtures --asegurar rapid-chat
    python3 -m gestor_modelos.humo_fixtures --asegurar-todas --comprobar
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import struct
import sys
import tempfile
import time
import zlib
from dataclasses import dataclass, field
from urllib.parse import urlsplit

from . import util

VERSION_MANIFIESTO = 1
VARIABLE_RAIZ = "BRIDA_HUMO_FIXTURES"
VARIABLE_SIN_DESCARGA = "BRIDA_HUMO_SIN_DESCARGAS"
SUBDIR_TMP = "humo"
MAXIMO_FIXTURE_BYTES = 640 * 1024 * 1024  # 640 MiB por fixture
MAXIMO_TOTAL_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB para el catálogo completo (tres fixtures de modelos actuales)
TIMEOUT_DESCARGA_S = 60.0
_SHA256 = re.compile(r"^[0-9a-f]{64}$")
_REVISION = re.compile(r"^[0-9a-f]{40}$")
_TIPOS = frozenset({"texto", "imagen", "audio", "video"})
# Licencias permisivas admitidas para una fixture (el uso del modelo descargado debe estar permitido).
_LICENCIAS_PERMISIVAS = frozenset({"apache-2.0", "mit", "bsd-3-clause", "bsd-2-clause", "cc0-1.0"})
_HOSTS_PERMITIDOS = frozenset(
    {
        "huggingface.co",
        "cdn-lfs.huggingface.co",
        "cdn-lfs-us-1.hf.co",
        "cdn-lfs-eu-1.hf.co",
        "hf.co",
    }
)
# CDN oficiales del Hub: son los únicos destinos de 302 que admite la fixture (xet-bridge de AWS,
# el LFS clásico y sus alias). Se fijan aparte para que la allowlist de la redirección sea cerrada.
_HOSTS_CDN = frozenset(
    {
        "us.aws.cdn.hf.co",
        "cdn-lfs.huggingface.co",
        "cdn-lfs-us-1.hf.co",
        "cdn-lfs-eu-1.hf.co",
    }
)
_LOCAL = frozenset({"127.0.0.1", "::1", "localhost"})


def _archivo(ruta: str, url: str, bytes_: int, sha256: str) -> dict:
    return {"ruta": ruta, "url": url, "bytes": bytes_, "sha256": sha256}


def _hf(repo: str, revision: str, ruta: str) -> str:
    return f"https://huggingface.co/{repo}/resolve/{revision}/{ruta}"


_REV_RAPID = "da28692b5f139cb0ec58a356b437486b7dac7462"
_REPO_RAPID = "mlx-community/Qwen3.5-0.8B-4bit"
_REV_OLLAMA = "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0"
_REPO_OLLAMA = "unsloth/Qwen3.5-0.8B-GGUF"
_REV_PRISM = "40e40ecfe50bdfab51628042b1f8f4e97f08acd0"
_REPO_PRISM = "prism-ml/Ternary-Bonsai-1.7B-gguf"
_REV_LORA = "ca0dbfd4ddc9f224d154265b5d64ce798c0815e0"
_REPO_LORA = "ChezRD/ternary-bonsai-1.7b-decision-lora"

# Catálogo cerrado: URL, revisión (commit) y SHA-256 de cada byte. No se acepta ninguna URL fuera de
# `_HOSTS_PERMITIDOS` ni un archivo sin hash. Las fixtures de texto son modelos actuales (Qwen3.5,
# publicados en 2026; apache-2.0) con su licencia declarada aquí.
CATALOGO = {
    "rapid-chat": {
        "revision": _REV_RAPID,
        "modelo": "humo-rapid",
        "tipo": "texto",
        "licencia": "apache-2.0",
        "prompt": "Responde solo: ok",
        "ruta_modelo": "modelo",
        "archivos": [
            _archivo("modelo/" + nombre, _hf(_REPO_RAPID, _REV_RAPID, nombre), bytes_, sha)
            for nombre, bytes_, sha in (
                ("chat_template.jinja", 7755, "273d8e0e683b885071fb17e08d71e5f2a5ddfb5309756181681de4f5a1822d80"),
                ("config.json", 3112, "ba7770da23eae5ebd6827571f086e331956b33f4442a9e876fb4aa10969a6772"),
                ("model.safetensors", 625229487, "f5a0d9dd3efa73510542a8023d610ff26be2b4b020d181cfc4bedaa1fcc5dd9e"),
                (
                    "model.safetensors.index.json",
                    71473,
                    "6e48f2fa5d6f033a6d77bf833abfa9698ca24d1715ecea4c67447bcfaee44650",
                ),
                (
                    "preprocessor_config.json",
                    390,
                    "27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516",
                ),
                (
                    "processor_config.json",
                    1300,
                    "14932921ca485d458a04dafd8069fbb0a4505622a48208d19ed247115801385b",
                ),
                ("tokenizer.json", 19989343, "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
                (
                    "tokenizer_config.json",
                    1139,
                    "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182",
                ),
                (
                    "video_preprocessor_config.json",
                    385,
                    "7768af27c1fafa9cc9011c1dc20067e03f8915e03b63504550e11d5066986d13",
                ),
                ("vocab.json", 6722759, "ce99b4cb2983d118806ce0a8b777a35b093e2000a503ebde25853284c9dfa003"),
            )
        ],
    },
    "ollama-chat": {
        "revision": _REV_OLLAMA,
        "modelo": "humo-ollama",
        "tipo": "texto",
        "licencia": "apache-2.0",
        "prompt": "Responde solo: ok",
        "ruta_modelo": "modelo/Qwen3.5-0.8B-Q4_K_M.gguf",
        "archivos": [
            _archivo(
                "modelo/Qwen3.5-0.8B-Q4_K_M.gguf",
                _hf(_REPO_OLLAMA, _REV_OLLAMA, "Qwen3.5-0.8B-Q4_K_M.gguf"),
                532517120,
                "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517",
            )
        ],
    },
    "prism-bonsai": {
        "revision": _REV_PRISM,
        "modelo": "Bonsai-1.7B-PQ2_0",
        "tipo": "texto",
        "licencia": "apache-2.0",
        "prompt": "Responde solo: ok",
        "ruta_modelo": "modelo/Ternary-Bonsai-1.7B-PQ2_0.gguf",
        "archivos_extra": {"lora": "modelo/lora.gguf"},
        "archivos": [
            _archivo(
                "modelo/Ternary-Bonsai-1.7B-PQ2_0.gguf",
                _hf(_REPO_PRISM, _REV_PRISM, "Ternary-Bonsai-1.7B-PQ2_0.gguf"),
                463290464,
                "de68ba48a8dacb21979915991e7741b917869d71410a370df951c0c3a237ae50",
            ),
            _archivo(
                "modelo/lora.gguf",
                _hf(_REPO_LORA, _REV_LORA, "m17_tiny25_single.gguf"),
                74115264,
                "d8b625e53afdc98e8fbc39ff0d70e26f3d7814bcfc5748a0c8496e018c495b52",
            ),
        ],
    },
}

if sum(a["bytes"] for f in CATALOGO.values() for a in f["archivos"]) > MAXIMO_TOTAL_BYTES:
    raise RuntimeError("el catálogo de fixtures de humo supera el máximo total permitido")


class FixtureAusente(RuntimeError):
    """No hay fixture provisionada: el humo se aplaza sin descargar nada."""


class FixtureInvalida(RuntimeError):
    """La fixture existe pero no cumple el contrato: el humo falla cerrado."""


@dataclass(frozen=True)
class Fixture:
    id: str
    raiz: str
    revision: str
    modelo: str
    tipo: str
    datos: dict
    archivos: tuple = field(default_factory=tuple)

    @property
    def salida(self) -> dict:
        return dict(self.datos.get("salida") or {})

    @property
    def prompt(self) -> str:
        return str(self.datos.get("prompt") or "Responde solo: ok")

    def ruta(self, relativa: str) -> str:
        """Ruta segura dentro de la fixture (sin `..` ni rutas absolutas)."""
        if not isinstance(relativa, str) or not relativa or os.path.isabs(relativa):
            raise FixtureInvalida(f"ruta de fixture no válida: {relativa!r}")
        destino = os.path.realpath(os.path.join(self.raiz, relativa))
        if os.path.commonpath((destino, os.path.realpath(self.raiz))) != os.path.realpath(self.raiz):
            raise FixtureInvalida(f"ruta de fixture fuera de su carpeta: {relativa!r}")
        return destino

    def ruta_modelo(self) -> str:
        """Carpeta o archivo del modelo (por defecto «modelo» dentro de la fixture)."""
        return self.ruta(str(self.datos.get("ruta_modelo") or "modelo"))

    def ruta_archivo(self, clave: str) -> str | None:
        extra = self.datos.get("archivos_extra") or {}
        relativa = extra.get(clave)
        return self.ruta(str(relativa)) if relativa else None

    def sha256_manifiesto(self) -> str:
        with open(os.path.join(self.raiz, "manifest.json"), "rb") as f:
            return hashlib.sha256(f.read()).hexdigest()


def en_pruebas(entorno: dict | None = None) -> bool:
    """True dentro de una prueba aislada: nunca se descarga nada real ni se escribe fuera de su sandbox."""
    env = os.environ if entorno is None else entorno
    return bool(str(env.get("GESTOR_PRUEBA") or "").strip())


def raiz_fixtures(entorno: dict | None = None) -> str:
    """Raíz de fixtures: `BRIDA_HUMO_FIXTURES`; en pruebas `$BRIDA_TMP/humo`; si no, `<datos>/humo`."""
    env = os.environ if entorno is None else entorno
    directa = str(env.get(VARIABLE_RAIZ) or "").strip()
    if directa:
        return os.path.abspath(os.path.expanduser(directa))
    tmp = str(env.get("BRIDA_TMP") or "").strip()
    if en_pruebas(env):
        if tmp:
            return os.path.join(os.path.abspath(os.path.expanduser(tmp)), SUBDIR_TMP)
        from . import rutas

        base = getattr(rutas, "PRUEBA", "") or getattr(rutas, "NVME_PRUEBAS", "")
        if base:
            return os.path.join(os.path.abspath(base), SUBDIR_TMP)
    from . import rutas

    datos = getattr(rutas, "raiz_datos", None)
    if callable(datos):
        base = str(datos() or "").strip()
        if base:
            return os.path.join(os.path.abspath(os.path.expanduser(base)), SUBDIR_TMP)
    if tmp:
        return os.path.join(os.path.abspath(os.path.expanduser(tmp)), SUBDIR_TMP)
    base = getattr(rutas, "PRUEBA", "") or getattr(rutas, "NVME_PRUEBAS", "")
    if not base:
        raise FixtureAusente(
            f"no hay raíz de fixtures: define {VARIABLE_RAIZ} o BRIDA_TMP (no se usa ninguna ruta personal)"
        )
    return os.path.join(os.path.abspath(base), SUBDIR_TMP)


def _sha_archivo(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        for bloque in iter(lambda: f.read(1 << 20), b""):
            h.update(bloque)
    return h.hexdigest()


def _leer_json(ruta: str, etiqueta: str) -> dict:
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except FileNotFoundError:
        raise FixtureAusente(etiqueta) from None
    except (OSError, ValueError) as error:
        raise FixtureInvalida(f"{etiqueta}: {type(error).__name__}") from None
    if not isinstance(datos, dict):
        raise FixtureInvalida(f"{etiqueta}: el manifiesto no es un objeto")
    return datos


def cargar(ident: str, *, raiz: str | None = None, comprobar: bool = True, entorno: dict | None = None) -> Fixture:
    """Carga y verifica la fixture `ident`. Lanza FixtureAusente o FixtureInvalida con causa clara."""
    if not isinstance(ident, str) or not re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,63}", ident or ""):
        raise FixtureInvalida(f"identificador de fixture no válido: {ident!r}")
    try:
        base = raiz or raiz_fixtures(entorno)
    except FixtureAusente as error:
        raise FixtureAusente(f"{ident}: {error}") from None
    carpeta = os.path.join(base, ident)
    manifiesto = os.path.join(carpeta, "manifest.json")
    if not os.path.isdir(carpeta):
        raise FixtureAusente(f"{ident}: falta la carpeta {carpeta}")
    datos = _leer_json(manifiesto, f"{ident}: falta manifest.json en {carpeta}")
    if datos.get("version") != VERSION_MANIFIESTO:
        raise FixtureInvalida(f"{ident}: versión de manifiesto no soportada ({datos.get('version')!r})")
    if datos.get("id") != ident:
        raise FixtureInvalida(f"{ident}: el manifiesto declara id {datos.get('id')!r}")
    revision = datos.get("revision")
    if not isinstance(revision, str) or not _REVISION.fullmatch(revision):
        raise FixtureInvalida(f"{ident}: revisión inmutable ausente o inválida (se espera un commit de 40 hex)")
    modelo = datos.get("modelo")
    if not isinstance(modelo, str) or not modelo.strip():
        raise FixtureInvalida(f"{ident}: falta el identificador de modelo")
    tipo = str(datos.get("tipo") or "").strip().lower()
    if tipo not in _TIPOS:
        raise FixtureInvalida(f"{ident}: tipo de salida no válido ({tipo!r}); usa {'/'.join(sorted(_TIPOS))}")
    archivos = datos.get("archivos")
    if not isinstance(archivos, list) or not archivos:
        raise FixtureInvalida(f"{ident}: el manifiesto no declara archivos")
    fixture = Fixture(
        id=ident,
        raiz=os.path.realpath(carpeta),
        revision=revision,
        modelo=modelo.strip(),
        tipo=tipo,
        datos=datos,
        archivos=tuple(archivos),
    )
    vistos = set()
    for entrada in archivos:
        if not isinstance(entrada, dict):
            raise FixtureInvalida(f"{ident}: entrada de archivo no válida")
        relativa = entrada.get("ruta")
        if relativa in vistos:
            raise FixtureInvalida(f"{ident}: archivo repetido {relativa!r}")
        vistos.add(relativa)
        bytes_esperados = entrada.get("bytes")
        sha = entrada.get("sha256")
        if not isinstance(bytes_esperados, int) or isinstance(bytes_esperados, bool) or bytes_esperados <= 0:
            raise FixtureInvalida(f"{ident}: {relativa}: bytes debe ser un entero positivo")
        if not isinstance(sha, str) or not _SHA256.fullmatch(sha):
            raise FixtureInvalida(f"{ident}: {relativa}: SHA-256 ausente o inválido")
        ruta = fixture.ruta(str(relativa))
        if not os.path.isfile(ruta):
            raise FixtureInvalida(f"{ident}: falta el archivo {relativa!r}")
        if comprobar:
            reales = os.path.getsize(ruta)
            if reales != bytes_esperados:
                raise FixtureInvalida(f"{ident}: {relativa}: tamaño {reales} != {bytes_esperados} del manifiesto")
            if _sha_archivo(ruta) != sha:
                raise FixtureInvalida(f"{ident}: {relativa}: SHA-256 no coincide con el manifiesto")
    modelo = fixture.ruta_modelo()
    if not os.path.exists(modelo):
        raise FixtureInvalida(f"{ident}: falta la ruta del modelo ({fixture.datos.get('ruta_modelo') or 'modelo'})")
    # Lo que el humo carga de verdad (modelo y extras, como el LoRA) tiene que estar cubierto por el
    # manifiesto verificado: no vale un archivo presente pero sin SHA.
    declaradas = {str(entrada.get("ruta")) for entrada in archivos}
    _exigir_cubierta(ident, fixture, fixture.ruta_modelo(), declaradas)
    for nombre, relativa in (fixture.datos.get("archivos_extra") or {}).items():
        if relativa:
            _exigir_cubierta(ident, fixture, fixture.ruta(str(relativa)), declaradas, etiqueta=str(nombre))
    return fixture


def _exigir_cubierta(ident: str, fixture: Fixture, ruta: str, declaradas: set, *, etiqueta: str = "modelo") -> None:
    """La ruta usada por el humo debe estar declarada en `archivos` (archivo exacto o dentro de una carpeta)."""
    relativa = os.path.relpath(ruta, fixture.raiz)
    if os.path.isdir(ruta):
        cubierta = any(d == relativa or d.startswith(relativa + os.sep) for d in declaradas)
    else:
        cubierta = relativa in declaradas
    if not cubierta:
        raise FixtureInvalida(f"{ident}: {etiqueta} «{relativa}» no está declarado con su SHA en el manifiesto")


def _ruta_relativa(relativa: str) -> str:
    """Ruta relativa normalizada y segura: sin absolutas, sin `..` y sin escapar de la fixture."""
    if not isinstance(relativa, str) or not relativa.strip():
        raise FixtureInvalida(f"ruta de fixture no válida: {relativa!r}")
    if os.path.isabs(relativa):
        raise FixtureInvalida(f"ruta de fixture absoluta: {relativa!r}")
    normal = os.path.normpath(relativa)
    if normal in (".", "..") or normal.startswith(".." + os.sep):
        raise FixtureInvalida(f"ruta de fixture fuera de su carpeta: {relativa!r}")
    return normal.replace(os.sep, "/")


def _validar_url(url: str, *, permitir_http_local: bool = False, redireccion: bool = False) -> str:
    """Solo https de la allowlist; con `redireccion` se admiten también los CDN oficiales del Hub.

    http queda reducido a loopback y solo si la prueba lo autoriza. La allowlist es cerrada en cada salto."""
    etiqueta = "redirección de fixture" if redireccion else "URL de fixture"
    if not isinstance(url, str) or not url.strip():
        raise FixtureInvalida("el origen de la fixture no declara URL")
    partes = urlsplit(url)
    if partes.username or partes.password or partes.fragment:
        raise FixtureInvalida(f"{etiqueta} no válida: {url.split('@')[-1][:120]}")
    host = (partes.hostname or "").lower()
    oficiales = _HOSTS_PERMITIDOS | _HOSTS_CDN if redireccion else _HOSTS_PERMITIDOS
    if partes.scheme == "https" and host in oficiales:
        return url
    if permitir_http_local and partes.scheme == "http" and host in _LOCAL:
        return url
    raise FixtureInvalida(f"{etiqueta} fuera de la allowlist: {url}")


def _validar_redireccion(url: str, *, permitir_http_local: bool = False) -> str:
    """Cada salto (incluido el final) debe ser https de la allowlist cerrada (Hub o CDN oficiales)."""
    return _validar_url(url, permitir_http_local=permitir_http_local, redireccion=True)


def _validar_spec(ident: str, spec: dict, *, permitir_http_local: bool = False) -> list[dict]:
    """Valida el catálogo antes de tocar la red: revisión inmutable, tipos, rutas, bytes, SHA y tamaño."""
    if not isinstance(spec, dict):
        raise FixtureInvalida(f"{ident}: la especificación de la fixture no es un objeto")
    revision = spec.get("revision")
    if not isinstance(revision, str) or not _REVISION.fullmatch(revision):
        raise FixtureInvalida(f"{ident}: revisión inmutable ausente o inválida (se espera un commit de 40 hex)")
    if not isinstance(spec.get("modelo"), str) or not spec["modelo"].strip():
        raise FixtureInvalida(f"{ident}: falta el identificador de modelo")
    tipo = str(spec.get("tipo") or "").strip().lower()
    if tipo not in _TIPOS:
        raise FixtureInvalida(f"{ident}: tipo de salida no válido ({tipo!r}); usa {'/'.join(sorted(_TIPOS))}")
    if spec.get("licencia") is not None and str(spec.get("licencia") or "").strip() not in _LICENCIAS_PERMISIVAS:
        raise FixtureInvalida(f"{ident}: licencia no permisiva o desconocida ({spec.get('licencia')!r})")
    archivos = spec.get("archivos")
    if not isinstance(archivos, list) or not archivos:
        raise FixtureInvalida(f"{ident}: el catálogo no declara archivos")
    total = 0
    vistos = set()
    for entrada in archivos:
        if not isinstance(entrada, dict):
            raise FixtureInvalida(f"{ident}: entrada de archivo no válida")
        ruta = _ruta_relativa(entrada.get("ruta"))
        if ruta in vistos:
            raise FixtureInvalida(f"{ident}: archivo repetido {ruta!r}")
        vistos.add(ruta)
        bytes_ = entrada.get("bytes")
        sha = entrada.get("sha256")
        if not isinstance(bytes_, int) or isinstance(bytes_, bool) or bytes_ <= 0:
            raise FixtureInvalida(f"{ident}: {ruta}: bytes debe ser un entero positivo")
        if not isinstance(sha, str) or not _SHA256.fullmatch(sha):
            raise FixtureInvalida(f"{ident}: {ruta}: SHA-256 ausente o inválido")
        if bool(entrada.get("url")) == bool(entrada.get("sintetica")):
            raise FixtureInvalida(f"{ident}: {ruta}: declara una URL o una generación sintética, no ambas")
        if entrada.get("url"):
            _validar_url(str(entrada["url"]), permitir_http_local=permitir_http_local)
        else:
            if not isinstance(entrada["sintetica"], dict):
                raise FixtureInvalida(f"{ident}: {ruta}: la generación sintética no es un objeto")
        total += bytes_
    if total > MAXIMO_FIXTURE_BYTES:
        raise FixtureInvalida(
            f"{ident}: la fixture ocupa {total} bytes y supera el máximo de {MAXIMO_FIXTURE_BYTES} bytes"
        )
    ruta_modelo = _ruta_relativa(spec.get("ruta_modelo") or "modelo")
    cubierta = any(r == ruta_modelo or r.startswith(ruta_modelo + "/") for r in vistos)
    if not cubierta:
        raise FixtureInvalida(f"{ident}: la ruta del modelo {ruta_modelo!r} no está declarada con su SHA")
    extras = spec.get("archivos_extra") or {}
    if not isinstance(extras, dict):
        raise FixtureInvalida(f"{ident}: archivos_extra no es un objeto")
    for nombre, relativa in extras.items():
        if not relativa:
            continue
        ruta_extra = _ruta_relativa(str(relativa))
        if ruta_extra not in vistos:
            raise FixtureInvalida(f"{ident}: el extra {nombre!r} ({ruta_extra}) no está declarado con su SHA")
    return archivos


def _datos_sinteticos(ident: str, ruta: str, generacion: dict) -> bytes:
    """Bytes deterministas de una fixture sintética (sin red): texto o un PNG mínimo."""
    tipo = str(generacion.get("tipo") or "").strip().lower()
    if tipo == "texto":
        return str(generacion.get("contenido") or "").encode("utf-8")
    if tipo == "png":
        ancho = int(generacion.get("ancho") or 2)
        alto = int(generacion.get("alto") or 3)
        if not 1 <= ancho <= 4096 or not 1 <= alto <= 4096:
            raise FixtureInvalida(f"{ident}: {ruta}: dimensiones sintéticas fuera de rango")

        def bloque(tipo_bloque: bytes, datos: bytes) -> bytes:
            return (
                struct.pack(">I", len(datos)) + tipo_bloque + datos + struct.pack(">I", zlib.crc32(tipo_bloque + datos))
            )

        ihdr = struct.pack(">IIBBBBB", ancho, alto, 8, 2, 0, 0, 0)
        fila = b"\x00" + b"\x00\x00\x00" * ancho
        return (
            b"\x89PNG\r\n\x1a\n"
            + bloque(b"IHDR", ihdr)
            + bloque(b"IDAT", zlib.compress(fila * alto))
            + bloque(b"IEND", b"")
        )
    raise FixtureInvalida(f"{ident}: {ruta}: generador sintético desconocido ({tipo!r})")


def _abrir_remoto(url: str, *, permitir_http_local: bool = False, **kwargs):
    from . import hf

    kwargs.setdefault("servicio", "la fixture de humo")
    kwargs.setdefault("hosts_autorizados", _HOSTS_PERMITIDOS)
    kwargs.setdefault("max_reintentos", 2)
    kwargs.setdefault("validar_redireccion", _validador_de_redireccion(permitir_http_local))
    return hf.abrir(url, **kwargs)


def _validador_de_redireccion(permitir_http_local: bool):
    def validar(destino: str) -> str:
        return _validar_redireccion(destino, permitir_http_local=permitir_http_local)

    return validar


def _descargar_archivo(
    ident: str,
    archivo: dict,
    destino: str,
    *,
    abrir=_abrir_remoto,
    permitir_http_local: bool = False,
    timeout: float = TIMEOUT_DESCARGA_S,
) -> None:
    """Descarga a `destino` con tope, verificando bytes y SHA; el corte de transporte se aplaza."""
    import http.client

    ruta = archivo["ruta"]
    try:
        respuesta = abrir(archivo["url"], permitir_http_local=permitir_http_local, timeout=timeout)
    except FixtureInvalida:
        raise
    except Exception as error:  # ErrorHf, URLError, OSError…: se aplaza, no se declara inválida
        motivo = str(error).replace(archivo["url"], "<url>")
        raise FixtureAusente(f"{ident}: no se pudo descargar {ruta}: {motivo[:200]}") from None
    esperado = archivo["bytes"]
    h = hashlib.sha256()
    total = 0
    try:
        with open(destino, "wb") as f:
            while True:
                try:
                    bloque = respuesta.read(1 << 20)
                except (http.client.IncompleteRead, ConnectionError, OSError):
                    raise FixtureAusente(f"{ident}: {ruta}: la conexión se cortó a mitad de la descarga") from None
                if not bloque:
                    break
                total += len(bloque)
                if total > esperado:
                    raise FixtureInvalida(f"{ident}: {ruta}: la descarga supera los bytes declarados")
                h.update(bloque)
                f.write(bloque)
            f.flush()
            os.fsync(f.fileno())
    except (FixtureInvalida, FixtureAusente):
        _borrar(destino)
        raise
    except OSError as error:
        _borrar(destino)
        raise FixtureAusente(f"{ident}: no se pudo guardar {ruta}: {type(error).__name__}") from None
    finally:
        try:
            respuesta.close()
        except OSError:
            pass
    if total != esperado:
        _borrar(destino)
        raise FixtureAusente(f"{ident}: {ruta}: la descarga se cortó ({total} de {esperado} bytes)")
    if h.hexdigest() != archivo["sha256"]:
        _borrar(destino)
        raise FixtureInvalida(f"{ident}: {ruta}: el SHA-256 descargado no coincide con el fijado")


def _borrar(ruta: str) -> None:
    try:
        os.unlink(ruta)
    except OSError:
        pass


def _ruta_candado(base: str, ident: str) -> str:
    return os.path.join(base, f".{ident}.lock")


def _adquirir_candado(ident: str, base: str):
    """Toma `util.cerrojo` no bloqueante sobre `.<id>.lock` y mantiene abierto su descriptor.

    La propiedad y la vida del candado las garantiza el kernel: mientras el descriptor siga abierto el
    candado está tomado, y si el proceso muere el kernel lo libera solo (no hay que envejecer ningún
    `mtime`). Dentro del archivo se anota PID y hora solo como información para la causa del aplazamiento."""
    ruta = _ruta_candado(base, ident)
    try:
        candado = util.cerrojo(ruta, no_seguir=True, no_bloqueante=True, plazo_s=0.05)
        candado.__enter__()
    except OSError as error:
        raise FixtureAusente(f"{ident}: no se pudo abrir el candado de descarga: {type(error).__name__}") from None
    if not candado.adquirido:
        try:
            with open(ruta, "rb") as archivo:
                info = _info_candado(archivo.fileno())
        except OSError:
            info = "sin información del titular"
        raise FixtureAusente(
            f"{ident}: otra comprobación está descargando la fixture; se reintenta ({info})"
        ) from None
    descriptor = candado.descriptor
    try:
        os.ftruncate(descriptor, 0)
        os.lseek(descriptor, 0, os.SEEK_SET)
        hora = time.strftime("%Y-%m-%dT%H:%M:%S%z")
        os.write(descriptor, f"pid={os.getpid()} hora={hora}\n".encode("utf-8"))
        os.fsync(descriptor)
    except OSError:
        pass
    return candado, ruta


def _info_candado(descriptor: int) -> str:
    """Lee la información (PID y hora) que dejó el titular actual; no decide la propiedad."""
    try:
        os.lseek(descriptor, 0, os.SEEK_SET)
        datos = os.read(descriptor, 200).decode("utf-8", "replace").strip()
    except OSError:
        datos = ""
    return datos or "sin información del titular"


def _liberar_candado(candado) -> None:
    """Libera únicamente el candado adquirido por esta invocación; el archivo de candado no se borra.

    El archivo `.<id>.lock` es permanente a propósito: borrarlo abre una carrera real. Si el titular hace
    `unlink` mientras otra invocación ya abrió ese mismo inodo pero aún no pudo bloquearlo, al soltar el
    `flock` la otra consigue el candado sobre el inodo ya borrado y una tercera invocación crea un inodo
    nuevo y también lo consigue: dos descargas a la vez. Sin `unlink`, todas las invocaciones abren siempre
    el mismo inodo y el kernel serializa de verdad (`test_borrar_el_candado_permitiria_dos_titulares`).
    Por eso aquí solo se cierra el descriptor a través del cerrojo compartido."""
    candado.__exit__(None, None, None)


def _provisionar(
    ident: str,
    spec: dict,
    base: str,
    *,
    abrir=_abrir_remoto,
    permitir_http_local: bool = False,
    timeout: float = TIMEOUT_DESCARGA_S,
) -> Fixture:
    """Descarga/genera en una carpeta de paso y publica la fixture con un rename atómico."""
    archivos = _validar_spec(ident, spec, permitir_http_local=permitir_http_local)
    try:
        os.makedirs(base, mode=0o700, exist_ok=True)
    except OSError as error:
        raise FixtureAusente(f"{ident}: no se pudo crear la raíz de fixtures {base}: {type(error).__name__}") from None
    candado, _ruta_candado = _adquirir_candado(ident, base)
    paso = None
    try:
        paso = tempfile.mkdtemp(prefix=f".{ident}.parcial-", dir=base)
        for archivo in archivos:
            destino = os.path.join(paso, archivo["ruta"])
            os.makedirs(os.path.dirname(destino), mode=0o700, exist_ok=True)
            if archivo.get("url"):
                _descargar_archivo(
                    ident,
                    archivo,
                    destino,
                    abrir=abrir,
                    permitir_http_local=permitir_http_local,
                    timeout=timeout,
                )
            else:
                datos = _datos_sinteticos(ident, archivo["ruta"], archivo["sintetica"])
                if len(datos) != archivo["bytes"] or hashlib.sha256(datos).hexdigest() != archivo["sha256"]:
                    raise FixtureInvalida(f"{ident}: {archivo['ruta']}: la generación sintética no coincide con su SHA")
                with open(destino, "wb") as f:
                    f.write(datos)
                    f.flush()
                    os.fsync(f.fileno())
        crear(
            ident,
            paso,
            revision=spec["revision"],
            modelo=spec["modelo"],
            tipo=str(spec.get("tipo") or "texto"),
            salida=spec.get("salida"),
            prompt=spec.get("prompt"),
            ruta_modelo=str(spec.get("ruta_modelo") or "modelo"),
            archivos_extra=spec.get("archivos_extra"),
        )
        destino_final = os.path.join(base, ident)
        if os.path.exists(destino_final):
            # Otra comprobación ganó la carrera: si su copia es válida, se usa; si no, no se pisa.
            return cargar(ident, raiz=base)
        try:
            os.replace(paso, destino_final)
        except OSError as error:
            if os.path.exists(destino_final):
                return cargar(ident, raiz=base)
            raise FixtureAusente(f"{ident}: no se pudo publicar la fixture: {type(error).__name__}") from None
        paso = None
        _fsync_dir(base)
        return cargar(ident, raiz=base)
    finally:
        if paso:
            shutil.rmtree(paso, ignore_errors=True)
        _liberar_candado(candado)


def _fsync_dir(ruta: str) -> None:
    try:
        descriptor = os.open(ruta, os.O_RDONLY)
    except OSError:
        return
    try:
        os.fsync(descriptor)
    except OSError:
        pass
    finally:
        os.close(descriptor)


def asegurar(
    ident: str,
    *,
    raiz: str | None = None,
    catalogo: dict | None = None,
    permitir_en_pruebas: bool = False,
    permitir_http_local: bool = False,
    abrir=_abrir_remoto,
    timeout: float = TIMEOUT_DESCARGA_S,
) -> Fixture:
    """Devuelve la fixture, descargándola o generándola si aún no está; nunca sobrescribe una corrupta."""
    if not isinstance(ident, str) or not re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,63}", ident or ""):
        raise FixtureInvalida(f"identificador de fixture no válido: {ident!r}")
    try:
        base = os.path.abspath(os.path.expanduser(raiz or raiz_fixtures()))
    except FixtureAusente as error:
        raise FixtureAusente(f"{ident}: {error}") from None
    carpeta = os.path.join(base, ident)
    spec = (CATALOGO if catalogo is None else catalogo).get(ident)
    if os.path.isdir(carpeta):
        return _asegurar_preexistente(ident, base, spec, permitir_http_local=permitir_http_local)
    if spec is None:
        raise FixtureAusente(f"{ident}: no hay fixture ni origen conocido en el catálogo")
    sin_descarga = bool(str(os.environ.get(VARIABLE_SIN_DESCARGA) or "").strip())
    if not permitir_en_pruebas and (sin_descarga or en_pruebas()):
        raise FixtureAusente(
            f"{ident}: en pruebas no se descarga nada; prepara la fixture en {carpeta} o usa una prueba con servidor local"
        )
    return _provisionar(
        ident,
        spec,
        base,
        abrir=abrir,
        permitir_http_local=permitir_http_local,
        timeout=timeout,
    )


def _asegurar_preexistente(ident: str, base: str, spec: dict | None, *, permitir_http_local: bool = False) -> Fixture:
    """Carga una carpeta ya presente; si está catalogada, la ata al pin del catálogo (revisión y SHA).

    Un manifiesto autoconsistente no basta: los bytes tienen que ser los que fija el catálogo. Si difieren
    se rechaza con causa `pin` sin sobrescribir ni borrar la carpeta (nunca se destruye trabajo del usuario)."""
    try:
        fixture = cargar(ident, raiz=base)
    except FixtureAusente as error:
        raise FixtureInvalida(f"{ident}: la carpeta existe pero está incompleta: {error}") from None
    if spec is None:
        return fixture
    pin = _validar_spec(ident, spec, permitir_http_local=permitir_http_local)
    fijados = {(a["ruta"], a["sha256"]) for a in pin}
    locales = {(str(a.get("ruta")), str(a.get("sha256"))) for a in fixture.archivos}
    if fixture.revision != spec["revision"] or locales != fijados:
        sobran = sorted(r for r, _ in locales - fijados)
        faltan = sorted(r for r, _ in fijados - locales)
        detalle = "faltan/cambian " + ", ".join(faltan) if faltan else ""
        if sobran:
            detalle += ("; " if detalle else "") + "sobran " + ", ".join(sobran)
        raise FixtureInvalida(f"{ident}: la fixture preexistente no coincide con el pin del catálogo (pin: {detalle})")
    return fixture


def crear(
    ident: str,
    carpeta: str,
    *,
    revision: str,
    modelo: str,
    tipo: str = "texto",
    salida: dict | None = None,
    prompt: str | None = None,
    ruta_modelo: str = "modelo",
    archivos_extra: dict | None = None,
) -> str:
    """Escribe el manifiesto en `carpeta` (la propia carpeta de la fixture), con bytes y SHA-256.

    No descarga nada: `carpeta` ya debe contener los archivos (p. ej. un GGUF diminuto de pruebas)
    y debe ser `<raíz>/<id>` para que `cargar(id)` la encuentre. Devuelve la ruta del manifiesto.
    """
    if not _REVISION.fullmatch(revision or ""):
        raise FixtureInvalida("la revisión debe ser un commit de 40 hex")
    destino = os.path.abspath(os.path.expanduser(carpeta))
    if not os.path.isdir(destino):
        raise FixtureAusente(f"no existe la carpeta de la fixture: {carpeta}")
    archivos = []
    for actual, dirs, ficheros in os.walk(destino):
        dirs[:] = sorted(d for d in dirs if d not in ("__pycache__",))
        for nombre in sorted(ficheros):
            if actual == destino and nombre == "manifest.json":
                continue
            ruta = os.path.join(actual, nombre)
            relativa = os.path.relpath(ruta, destino)
            archivos.append({"ruta": relativa, "bytes": os.path.getsize(ruta), "sha256": _sha_archivo(ruta)})
    if not archivos:
        raise FixtureInvalida("la carpeta de la fixture no tiene archivos")
    manifiesto = {
        "version": VERSION_MANIFIESTO,
        "id": ident,
        "revision": revision,
        "modelo": modelo,
        "tipo": tipo,
        "ruta_modelo": ruta_modelo,
        "prompt": prompt or "Responde solo: ok",
        "salida": salida or {"tipo": tipo, "min_bytes": 1},
        "archivos": archivos,
    }
    if archivos_extra:
        manifiesto["archivos_extra"] = archivos_extra
    salida_manifiesto = os.path.join(destino, "manifest.json")
    with open(salida_manifiesto, "w", encoding="utf-8") as f:
        json.dump(manifiesto, f, ensure_ascii=False, indent=1, sort_keys=True)
        f.write("\n")
    return salida_manifiesto


def estado(raiz: str | None = None) -> list[dict]:
    """Lista las fixtures presentes con su validez, sin lanzar por una corrupta."""
    base = raiz or raiz_fixtures()
    if not os.path.isdir(base):
        return []
    filas = []
    for ident in sorted(os.listdir(base)):
        if not os.path.isdir(os.path.join(base, ident)):
            continue
        try:
            fx = cargar(ident, raiz=base)
            filas.append({"id": ident, "estado": "ok", "revision": fx.revision, "modelo": fx.modelo})
        except (FixtureAusente, FixtureInvalida) as error:
            filas.append({"id": ident, "estado": "fallo", "detalle": str(error)})
    return filas


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Fixtures locales del humo semántico")
    parser.add_argument("--raiz", help=f"raíz de fixtures (por defecto {VARIABLE_RAIZ} o $BRIDA_TMP/{SUBDIR_TMP})")
    parser.add_argument(
        "--comprobar", action="store_true", help="verifica todas las fixtures y sale con error si falla"
    )
    parser.add_argument("--crear", nargs=2, metavar=("ID", "CARPETA"), help="escribe el manifiesto de una fixture")
    parser.add_argument("--asegurar", metavar="ID", help="descarga o genera la fixture si falta")
    parser.add_argument(
        "--asegurar-todas", action="store_true", help="descarga o genera todas las fixtures del catálogo"
    )
    parser.add_argument("--revision")
    parser.add_argument("--modelo")
    parser.add_argument("--tipo", default="texto", choices=sorted(_TIPOS))
    parser.add_argument("--prompt")
    parser.add_argument("--ruta-modelo", default="modelo")
    args = parser.parse_args(argv)
    if args.crear:
        if not args.revision or not args.modelo:
            parser.error("--crear exige --revision y --modelo")
        ruta = crear(
            args.crear[0],
            args.crear[1],
            revision=args.revision,
            modelo=args.modelo,
            tipo=args.tipo,
            prompt=args.prompt,
            ruta_modelo=args.ruta_modelo,
        )
        print(ruta)
        return 0
    if args.asegurar or args.asegurar_todas:
        ids = sorted(CATALOGO) if args.asegurar_todas else [args.asegurar]
        for ident in ids:
            fixture = asegurar(ident, raiz=args.raiz)
            print(
                json.dumps(
                    {
                        "id": fixture.id,
                        "revision": fixture.revision,
                        "modelo": fixture.modelo,
                        "bytes": sum(int(a["bytes"]) for a in fixture.archivos),
                    },
                    ensure_ascii=False,
                )
            )
        if not args.comprobar:
            return 0
    filas = estado(args.raiz)
    for fila in filas:
        print(json.dumps(fila, ensure_ascii=False))
    if not args.comprobar:
        return 0
    return 0 if filas and all(f["estado"] == "ok" for f in filas) else 1


if __name__ == "__main__":
    sys.exit(main())
