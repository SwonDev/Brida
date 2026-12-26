"""Reglas de un motor integrado: puerta de confianza, descriptor y comprobación del binario.

Sin estado ni red: recibe lo que GitHub publica y decide. Del README solo salen el nombre del programa, la suborden y
qué opción recibe el modelo; ningún otro argumento llega a la línea de órdenes.
"""
from __future__ import annotations

import datetime as _dt
import hashlib
import os
import platform
import re
import shlex
import time

from . import cantidades, motores

LICENCIAS = frozenset({"MIT", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "ISC", "Zlib", "0BSD"})
MIN_ESTRELLAS = 500
MAX_DIAS_SIN_ACTIVIDAD = 90
MAX_GIB_PRUEBA = 8.0

MARCADORES = ("{modelo}", "{host}", "{puerto}", "{api_key}")
SUBORDENES = ("serve", "server")
OPCIONES_MODELO = ("--model", "-m", "--model-path", "--model-dir")
INTERPRETES = ("python", "python3", "uv", "uvx", "npx", "pnpm", "docker", "cargo", "brew", "sudo", "bash", "sh")
CLAVES = frozenset({"version", "nombre", "repo", "asset", "binario", "orden", "salud", "cache_modelos", "formatos",
                    "modelo_como", "modelo_prueba", "requisitos", "licencia", "verificacion",
                    "autenticacion_interna"})

RE_REPO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,99}/[A-Za-z0-9][A-Za-z0-9._-]{0,99}\Z", re.ASCII)
_RE_ARGUMENTO = re.compile(r"[A-Za-z0-9_./:=-]{1,80}\Z", re.ASCII)
_RE_SALUD = re.compile(r"/[A-Za-z0-9_./-]{0,60}\Z", re.ASCII)
_RE_VARIABLE = re.compile(r"[A-Z][A-Z0-9]{0,30}(?:_[A-Z0-9]{1,30}){0,4}_(?:CACHE|CACHE_DIR|MODELS|MODELS_DIR)\Z")
_RE_DESCARGA = re.compile(r"\b(?:curl|wget)\b", re.IGNORECASE)
_RE_A_UN_INTERPRETE = re.compile(r"\|\s*(?:sudo\s+)?(?:(?:ba|z|da)?sh|python3?)\b", re.IGNORECASE)
_RE_INTERPRETE_DE_DESCARGA = re.compile(
    r"\b(?:ba|z)?sh\s+(?:-c\s+)?[\"']?(?:<\(|\$\()\s*(?:curl|wget)\b", re.IGNORECASE)
_RE_OPENAI = re.compile(r"openai[- ](?:compatible|api)|/v1/chat/completions", re.IGNORECASE)
_RE_ARM_MAC = re.compile(r"(?=.*(?:aarch64|arm64))(?=.*(?:apple|darwin|macos|osx))", re.IGNORECASE)
_RE_NO_SIRVE = re.compile(r"x86|x64|amd64|universal|linux|windows|ios|android|debug|symbols|dsym|\.app\.", re.IGNORECASE)


# ── Identidad ─────────────────────────────────────────────────────────────────────────────────────
def identificador(repo: str) -> str:
    return ("gen-" + re.sub(r"[^a-z0-9]+", "-", repo.lower()).strip("-"))[:64].rstrip("-")


def huella(repo: str, version: str, sha256: str) -> str:
    """Lo que se confirma: este repositorio, esta versión y estos bytes."""
    return hashlib.sha256(f"motor-integrado\n{repo}\n{version}\n{sha256}".encode()).hexdigest()


# ── Descriptor ────────────────────────────────────────────────────────────────────────────────────
def validar(d) -> dict:
    """El descriptor, o `SinMotor` con lo primero que no cumple. Se valida al generarlo y cada vez que se usa: el
    archivo de estado no es de fiar."""
    def exigir(condicion, que):
        if not condicion:
            raise motores.SinMotor(f"descriptor no válido: {que}")

    exigir(isinstance(d, dict) and set(d) == CLAVES and d["version"] == 1, "claves o versión inesperadas")
    exigir(d["autenticacion_interna"] == "api_key_argv", "este motor no admite autenticación interna")
    exigir(isinstance(d["nombre"], str) and 0 < len(d["nombre"]) <= 80, "nombre")
    exigir(isinstance(d["repo"], str) and RE_REPO.fullmatch(d["repo"]) and ".." not in d["repo"], "repo")
    exigir(isinstance(d["asset"], str) and 0 < len(d["asset"]) <= 300, "asset")
    try:
        re.compile(d["asset"])
    except re.error:
        exigir(False, "el patrón del asset no es una expresión regular")
    binario = d["binario"]
    exigir(isinstance(binario, str) and motores.NOMBRE_SEGURO.fullmatch(binario) and ".." not in binario, "binario")
    orden = d["orden"]
    exigir(isinstance(orden, list) and 0 < len(orden) <= 20 and all(isinstance(a, str) for a in orden), "orden")
    for argumento in orden:
        resto = argumento
        for marcador in MARCADORES:
            resto = resto.replace(marcador, "x")
        exigir(_RE_ARGUMENTO.fullmatch(resto) and "0.0.0.0" not in resto and "::" not in resto,
               f"argumento no permitido en la orden ({argumento[:40]!r})")
    exigir(all(sum(a.count(m) for a in orden) == 1 for m in MARCADORES),
           "la orden necesita una vez {modelo}, {host}, {puerto} y {api_key}")
    exigir(any(orden[i] == "--api-key" and orden[i + 1] == "{api_key}"
               for i in range(len(orden) - 1)), "{api_key} debe seguir a --api-key")
    exigir(isinstance(d["salud"], str) and _RE_SALUD.fullmatch(d["salud"]) and ".." not in d["salud"], "salud")
    caches = d["cache_modelos"]
    exigir(isinstance(caches, list) and len(caches) <= 6
           and all(isinstance(v, str) and _RE_VARIABLE.fullmatch(v) and not v.startswith(("DYLD", "LD_", "XDG"))
                   for v in caches), "cache_modelos")
    formatos = d["formatos"]
    exigir(isinstance(formatos, list) and formatos
           and all(isinstance(f, str) and re.fullmatch(r"[a-z0-9][a-z0-9-]{1,30}", f) for f in formatos), "formatos")
    exigir(d["modelo_como"] in ("ruta", "repo"), "modelo_como")
    prueba = d["modelo_prueba"]
    exigir(prueba is None or (isinstance(prueba, dict) and set(prueba) == {"repo", "revision", "patrones", "gib"}
                              and RE_REPO.fullmatch(str(prueba["repo"]))
                              and motores.COMMIT.fullmatch(str(prueba["revision"]))
                              and isinstance(prueba["patrones"], list) and prueba["patrones"]
                              and isinstance(prueba["gib"], (int, float)) and 0 < prueba["gib"] <= MAX_GIB_PRUEBA),
           "modelo_prueba")
    requisitos = d["requisitos"]
    exigir(isinstance(requisitos, dict) and set(requisitos) == {"macos_min", "chip"}
           and re.fullmatch(r"\d{2}(\.\d)?", str(requisitos["macos_min"]))
           and requisitos["chip"] == "apple_silicon", "requisitos")
    exigir(d["licencia"] in LICENCIAS, "licencia no permisiva")
    exigir(d["verificacion"] in ({"tipo": "digest_asset_publicado"}, {"tipo": "commit_exacto"}),
           "sin verificación de integridad no se integra")
    return d


# ── Puerta de confianza y deducción ───────────────────────────────────────────────────────────────
def release_estable(releases) -> dict | None:
    """La primera release publicada que no es borrador ni pre-release y cuya etiqueta es una versión estable."""
    for rel in releases if isinstance(releases, list) else []:
        if motores.release_es_estable(rel):
            return rel
    return None


def assets_candidatos(release: dict) -> list[dict]:
    return [a for a in release.get("assets") or []
            if str(a.get("name") or "").endswith((".tar.gz", ".tgz", ".zip"))
            and _RE_ARM_MAC.match(a["name"]) and not _RE_NO_SIRVE.search(a["name"])]


def _dias_desde(fecha, ahora: float) -> float:
    try:
        return (ahora - _dt.datetime.fromisoformat(str(fecha).replace("Z", "+00:00")).timestamp()) / 86400
    except ValueError:
        return float("inf")


def _ejecuta_un_script_remoto(readme: str) -> bool:
    """`curl … | sh`, `bash <(curl …)` y parecidos. Se mira lo que hay justo antes de cada tubería, hasta la anterior o el
    principio de su línea: así un README lleno de `curl` se lee una sola vez."""
    for tuberia in _RE_A_UN_INTERPRETE.finditer(readme):
        inicio = readme.rfind("|", 0, tuberia.start()) + 1
        inicio = max(inicio, readme.rfind("\n", inicio, tuberia.start()) + 1)
        if _RE_DESCARGA.search(readme, inicio, tuberia.start()):
            return True
    return _RE_INTERPRETE_DE_DESCARGA.search(readme) is not None


def puerta(info: dict, releases: list, readme: str, *, ahora: float | None = None, curado: bool = False) -> list[str]:
    """Motivos por los que NO se confía en el repositorio; lista vacía = pasa. A uno `curado`, que ya está en el registro
    con su receta revisada, no se le piden estrellas, y puede publicar solo su código."""
    ahora = ahora or time.time()
    motivos = []
    licencia = (info.get("license") or {}).get("spdx_id")
    if licencia not in LICENCIAS:
        motivos.append(f"licencia no permisiva o sin identificar ({licencia or 'ninguna'})")
    if info.get("archived") is not False:
        motivos.append("repositorio archivado")
    if not curado and int(info.get("stargazers_count") or 0) < MIN_ESTRELLAS:
        motivos.append(f"menos de {MIN_ESTRELLAS} estrellas")
    if _dias_desde(info.get("pushed_at"), ahora) > MAX_DIAS_SIN_ACTIVIDAD:
        motivos.append(f"sin actividad en {MAX_DIAS_SIN_ACTIVIDAD} días")
    release = release_estable(releases)
    if not release:
        motivos.append("sin ninguna release estable")
    else:
        assets = assets_candidatos(release)
        if curado and not assets:
            pass   # se compila con la receta del registro
        elif len(assets) != 1:
            motivos.append("la release no trae un binario macOS arm64" if not assets
                           else "varios binarios macOS arm64: no se elige a ciegas")
        elif not re.fullmatch(r"sha256:[0-9a-fA-F]{64}", str(assets[0].get("digest") or "")):
            motivos.append("el binario no publica sha256: sin verificación de integridad no se integra")
    if _ejecuta_un_script_remoto(readme.replace("\\\n", " ")):
        motivos.append("el README instala ejecutando un script remoto (curl | sh)")
    if not _RE_OPENAI.search(readme):
        motivos.append("no declara una API compatible con OpenAI")
    return motivos


def orden_servidor(readme: str) -> tuple[str, list[str], str] | None:
    """(programa, orden con marcadores, modelo del ejemplo) del primer ejemplo de servidor del README que nombra
    modelo, host y puerto."""
    for linea in readme.replace("\\\n", " ").splitlines():
        try:
            partes = shlex.split(linea.strip().removeprefix("$ "), comments=True)
        except ValueError:
            continue
        if len(partes) < 2:
            continue
        programa = os.path.basename(partes[0])
        suborden = [partes[1]] if partes[1] in SUBORDENES else []
        if programa in INTERPRETES or not motores.NOMBRE_SEGURO.fullmatch(programa):
            continue
        if not suborden and not re.search(r"[-_]server\Z", programa):
            continue
        opciones = {}
        for i, parte in enumerate(partes):
            nombre, igual, valor = parte.partition("=")
            if nombre in (*OPCIONES_MODELO, "--host", "--port", "--api-key") and (igual or i + 1 < len(partes)):
                opciones[nombre] = valor if igual else partes[i + 1]
        modelo = next((o for o in OPCIONES_MODELO if o in opciones), None)
        autenticacion = "--api-key" if "--api-key" in opciones else None
        if modelo and "--host" in opciones and "--port" in opciones:
            orden = [*suborden, modelo, "{modelo}", "--host", "{host}", "--port", "{puerto}"]
            if autenticacion:
                orden += [autenticacion, "{api_key}"]
            return programa, orden, opciones[modelo]
    return None


def _modelo_prueba(repo: str, info_hf) -> dict | None:
    """El modelo del ejemplo del README, si es un repositorio de Hugging Face pequeño: compatible por definición."""
    try:
        info = info_hf(repo)
        gib = sum(a["tam"] for a in info["archivos"]) / 2**30
    except Exception:  # noqa: BLE001 — sin él se prueba con un modelo ya instalado
        return None
    if info.get("gated") or not 0 < gib <= MAX_GIB_PRUEBA:
        return None
    return {"repo": repo, "revision": info["sha"], "patrones": ["*.safetensors", "*.json", "*.gguf", "*.jinja"],
            "gib": round(gib, 2)}


def deducir(info: dict, release: dict, readme: str, *, info_hf=None) -> dict:
    """Descriptor borrador de un repositorio que ya pasó la puerta. `SinMotor` si el README no basta."""
    servidor = orden_servidor(readme)
    if not servidor:
        raise motores.SinMotor("el README no muestra cómo servir un modelo indicando modelo, host y puerto")
    programa, orden, ejemplo = servidor
    if "{api_key}" not in orden:
        raise motores.SinMotor("este motor no admite autenticación interna con --api-key")
    # Sin programa publicado se compila su código (`motores_compilacion`), y ningún asset vale.
    asset = next((a["name"] for a in assets_candidatos(release)), None)
    version = str(release["tag_name"]).removeprefix("v")
    es_repo = bool(RE_REPO.fullmatch(ejemplo)) and not ejemplo.endswith(".gguf")
    formatos = [f for f in ("gguf", "mlx") if re.search(rf"\b{f}\b", readme, re.IGNORECASE)]
    prueba = _modelo_prueba(ejemplo, info_hf) if es_repo and info_hf else None
    if not formatos:
        if not prueba:
            raise motores.SinMotor("no declara GGUF ni MLX y su modelo de ejemplo no sirve para probarlo "
                                   f"(más de {cantidades.disco(MAX_GIB_PRUEBA * cantidades.GIB)} o inaccesible)")
        formatos = [identificador(info["full_name"])]   # formato propio: solo su modelo
    variables = sorted({v for v in re.findall(r"\b[A-Z][A-Z0-9_]{3,60}\b", readme) if _RE_VARIABLE.fullmatch(v)
                        and not v.startswith(("DYLD", "LD_", "XDG"))})[:5]
    return validar({
        "version": 1, "nombre": str(info.get("name") or programa)[:80], "repo": info["full_name"],
        "asset": "^" + re.escape(asset or "").replace(re.escape(version), r"[0-9]+(?:\.[0-9]+){1,3}") + "$",
        "binario": programa, "orden": orden, "salud": "/v1/models",
        "cache_modelos": sorted({"HF_HUB_CACHE", *variables}), "formatos": formatos,
        "modelo_como": "repo" if es_repo else "ruta", "modelo_prueba": prueba,
        "requisitos": {"macos_min": _macos_declarado(readme), "chip": "apple_silicon"},
        "licencia": info["license"]["spdx_id"], "verificacion": {"tipo": "digest_asset_publicado" if asset else "commit_exacto"},
        "autenticacion_interna": "api_key_argv"})


def _macos_declarado(readme: str) -> str:
    m = re.search(r"macOS\s+(\d{2}(?:\.\d)?)", readme)
    return m.group(1) if m else "14"


def cumple_requisitos(requisitos: dict, *, macos: str | None = None, maquina: str | None = None) -> str | None:
    """Por qué este Mac no los cumple; None si los cumple."""
    macos = macos or platform.mac_ver()[0]
    if (maquina or platform.machine()) != "arm64":
        return "necesita un Mac con Apple Silicon"
    if motores._clave_version(macos) < motores._clave_version(requisitos["macos_min"]):
        return f"necesita macOS {requisitos['macos_min']} o posterior (este Mac: {macos})"
    return None


# ── Binario ───────────────────────────────────────────────────────────────────────────────────────
def es_macho_arm64(ruta: str) -> bool:
    """Ejecutable Mach-O con código arm64 (un script o un binario x86 no valen, diga lo que diga el nombre)."""
    arm64 = 0x0100000C
    with open(ruta, "rb") as f:
        cabecera = f.read(4096)
    if cabecera[:4] == b"\xcf\xfa\xed\xfe":
        return int.from_bytes(cabecera[4:8], "little") == arm64
    paso = {b"\xca\xfe\xba\xbe": 20, b"\xca\xfe\xba\xbf": 32}.get(cabecera[:4])
    if not paso:
        return False
    cuantas = min(int.from_bytes(cabecera[4:8], "big"), 8)
    return any(int.from_bytes(cabecera[8 + i * paso:12 + i * paso], "big") == arm64 for i in range(cuantas))


def preparar_binario(etapa: str, nombre: str) -> None:
    """Deja el ejecutable del paquete en `etapa/nombre` (muchos lo traen dentro de una carpeta) y exige arm64."""
    arriba = os.path.join(etapa, nombre)
    if os.path.isdir(arriba):
        os.rename(arriba, arriba + ".d")
    hallados = [os.path.join(d, nombre) for d, _, archivos in os.walk(etapa)
                if nombre in archivos and os.path.relpath(d, etapa).count(os.sep) < 3]
    if len(hallados) != 1 or os.path.islink(hallados[0]):
        raise motores.SinMotor(f"el paquete no trae un único ejecutable «{nombre}»")
    if not es_macho_arm64(hallados[0]):
        raise motores.SinMotor(f"«{nombre}» no es un binario de Apple Silicon")
    if hallados[0] != arriba:
        os.symlink(os.path.relpath(hallados[0], etapa), arriba)
