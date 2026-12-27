"""Construcción del artefacto de un motor: descargas verificadas, código, sdists, entorno Python y servidor.

Las consultas a la API de GitHub salen por `_get_json`, que delega en `cliente_github`; aquí solo se
componen sus URL.
"""

from __future__ import annotations

import urllib.error
import urllib.request
import contextlib
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import time
import zipfile

from . import idioma, rutas, util
from . import avisos_seguridad

from .motores_registro import Aplazada, AvisosSinArreglo, COMMIT, DescargaExcedida, HuellaDistinta, NOMBRE_SEGURO, PYTHON_ENTORNOS, SinMotor, VERSION_ESTABLE, _get_json, _sin_v, ruta_registro
from .motores_versiones import _digest_esperado_pypi, _nombre_etiqueta, attestacion_pep740_esperada
from .motores_entorno import (
    _correr,
    _uv,
    _verificar_attestacion_pypi,
    conjunto_probado,
    entorno_instalacion,
    leer_lock,
    lock_cumple_requisitos,
    lock_del_registro,
    requisitos_lista,
    requisitos_pypi,
)


def _descargar(url: str, destino: str, sha256: str | None, tam: int) -> str:
    """Descarga con suma verificada si `sha256` se da; con None la calcula y la devuelve sin comparar."""
    h, n = hashlib.sha256(), 0
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (compatible; RuntimeDownloader/1.0)"})
    with urllib.request.urlopen(req, timeout=60) as r, open(destino, "wb") as f:
        while bloque := r.read(1 << 20):
            h.update(bloque)
            f.write(bloque)
            n += len(bloque)
            if tam and n > tam * 1.05 + (1 << 20):
                raise DescargaExcedida("la descarga es más grande de lo anunciado; se descarta")
    suma = h.hexdigest()
    if sha256 is not None and suma != sha256:
        raise HuellaDistinta(f"la huella no es la publicada ({suma[:12]}… frente a {sha256[:12]}…); no se instala")
    return suma


def _extraer_zip(archivo: str, destino: str) -> None:
    """Desempaqueta sin rutas absolutas, sin `..` y sin enlaces simbólicos (un zip malicioso no sale de su sitio)."""
    with zipfile.ZipFile(archivo) as z:
        for info in z.infolist():
            nombre = info.filename
            modo = info.external_attr >> 16
            if nombre.startswith("/") or ".." in nombre.split("/") or stat.S_ISLNK(modo):
                raise SinMotor(f"el paquete trae una ruta no permitida ({nombre}); no se instala")
        z.extractall(destino)
        for info in z.infolist():
            modo = (info.external_attr >> 16) & 0o777
            if modo and not info.is_dir():
                os.chmod(os.path.join(destino, info.filename), modo)


def _extraer_tar(archivo: str, destino: str) -> None:
    """Ternary Bonsai: un .tar.gz de binarios (llama.cpp de PrismML). Sin rutas absolutas ni «..», solo archivos,
    carpetas y enlaces simbólicos relativos que no salen del paquete (las dylib versionadas); el filtro «data» de
    tarfile lo vuelve a comprobar al extraer."""
    import tarfile

    with tarfile.open(archivo, "r:gz") as t:
        miembros = t.getmembers()
        for m in miembros:
            partes = m.name.split("/")
            if m.name.startswith("/") or ".." in partes or not (m.isfile() or m.isdir() or m.issym()):
                raise SinMotor(f"el paquete trae una ruta no permitida ({m.name}); no se instala")
            if m.issym():
                objetivo = os.path.normpath(os.path.join(os.path.dirname(m.name), m.linkname))
                if m.linkname.startswith("/") or objetivo.startswith(".."):
                    raise SinMotor(f"el paquete trae un enlace que sale de él ({m.name}); no se instala")
        t.extractall(destino, filter="data")


TOPE_CODIGO = 1 << 30   # el archivo de código de un repositorio; GitHub no dice antes cuánto ocupa


def _arbol_git(carpeta: str) -> bytes | None:
    """El identificador que git da al contenido de `carpeta` (su objeto «tree»), o None si está vacía."""
    entradas = []
    for e in os.scandir(carpeta):
        nombre = os.fsencode(e.name)
        if e.is_dir(follow_symlinks=False):
            hijo = _arbol_git(e.path)
            if hijo is not None:  # git no guarda carpetas vacías
                entradas.append((nombre + b"/", b"40000 " + nombre + b"\0" + hijo))
            continue
        modo = b"120000 " if e.is_symlink() else b"100755 " if e.stat().st_mode & stat.S_IXUSR else b"100644 "
        entradas.append((nombre, modo + nombre + b"\0" + util.blob_git(e.path)))
    if not entradas:
        return None
    cuerpo = b"".join(linea for _, linea in sorted(entradas))
    return hashlib.sha1(b"tree %d\0" % len(cuerpo) + cuerpo, usedforsecurity=False).digest()


def descargar_codigo(repo: str, commit: str, codigo: str, arbol: str | None = None) -> None:
    """Deja en `codigo` el código de `commit` sin usar git: el archivo que sirve GitHub, aceptado solo si su contenido da
    el mismo árbol que el commit. `arbol` es el fijado en el registro; sin él se pregunta a GitHub, que es también quien
    dice a qué commit apunta una etiqueta."""
    if not COMMIT.fullmatch(commit):
        raise SinMotor("commit no válido; no se instala")
    if arbol is None:
        datos = _get_json(f"https://api.github.com/repos/{repo}/git/commits/{commit}") or {}
        arbol = str((datos.get("tree") or {}).get("sha") or "") if datos.get("sha") == commit else ""
    if not COMMIT.fullmatch(arbol):
        raise SinMotor(f"no se pudo comprobar el contenido del commit {commit[:12]}; no se instala")
    archivo, extraido = f"{codigo}.tar.gz", f"{codigo}.extraido"
    try:
        _descargar(f"https://codeload.github.com/{repo}/tar.gz/{commit}", archivo, None, TOPE_CODIGO)
        _extraer_tar(archivo, extraido)
        raices = os.listdir(extraido)
        real = _arbol_git(os.path.join(extraido, raices[0])) if len(raices) == 1 else None
        if real is None or real.hex() != arbol:
            raise SinMotor(f"el código descargado no es el del commit {commit[:12]}; no se instala")
        os.rename(os.path.join(extraido, raices[0]), codigo)
    finally:
        with contextlib.suppress(OSError):
            os.unlink(archivo)
        shutil.rmtree(extraido, ignore_errors=True)


def _extraer_paquete(archivo: str, destino: str) -> None:
    if archivo.endswith((".tar.gz", ".tgz")):
        _extraer_tar(archivo, destino)
    else:
        _extraer_zip(archivo, destino)


# «sdist permitido con hash» (genérico, para el Autopiloto `autopiloto`). Un paquete que solo publica código fuente
# puede entrar si el registro lo nombra con su versión y el sha256 de ESE sdist, es Python puro (sin fuentes nativas) y,
# compilado en la etapa aislada, da una rueda `none-any`. Todo lo demás sigue siendo solo ruedas.
_FUENTES_NATIVAS = re.compile(
    r"\.(c|cc|cpp|cxx|c\+\+|h|hh|hpp|hxx|pyx|pxd|pxi|rs|f|for|f77|f90|f95|m|mm|cu|cuh|swift|go|zig)$"
    r"|(^|/)(Cargo\.toml|CMakeLists\.txt|meson\.build|configure|Makefile)$",
    re.I,
)


_RUEDA_PURA = re.compile(r"-(py3|py2\.py3|py3\d*)-none-any\.whl$")


def sdist_permitidos(m: dict) -> list[dict]:
    """La lista cerrada `origen.sdist_permitidos` del registro, validada: [{paquete, version, sha256}]."""
    res = []
    for p in (m.get("origen") or {}).get("sdist_permitidos") or []:
        if not (
            isinstance(p, dict)
            and set(p) <= {"paquete", "version", "sha256", "motivo"}
            and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,80}", str(p.get("paquete") or ""))
            and VERSION_ESTABLE.fullmatch(str(p.get("version") or ""))
            and re.fullmatch(r"[0-9a-f]{64}", str(p.get("sha256") or ""))
        ):
            raise SinMotor("sdist_permitidos: cada uno con paquete, versión estable y sha256 de 64 hexadecimales")
        res.append({"paquete": p["paquete"], "version": p["version"], "sha256": p["sha256"]})
    return res


def sdist_python_puro(ruta: str) -> None:
    """Un sdist (.tar.gz o .zip) sin rutas absolutas ni «..», sin enlaces y sin fuentes nativas; si no, SinMotor."""
    import tarfile

    if ruta.endswith(".zip"):
        with zipfile.ZipFile(ruta) as z:
            nombres = [(i.filename, False) for i in z.infolist()]
    else:
        with tarfile.open(ruta, "r:*") as t:
            nombres = [(i.name, i.issym() or i.islnk() or i.isdev()) for i in t.getmembers()]
    for nombre, raro in nombres:
        if raro or nombre.startswith("/") or ".." in nombre.split("/"):
            raise SinMotor(f"el sdist trae una entrada no permitida: {nombre[:120]}")
        if _FUENTES_NATIVAS.search(nombre):
            raise SinMotor(f"el sdist no es Python puro (trae {os.path.basename(nombre)[:80]}); no se compila")


def _nombres_directorio_acotado(ruta: str) -> list[str]:
    """Nombres de un directorio con listado acotado: un listado lento conserva lo leído y no cuelga la instalación."""
    nombres, _estado = rutas.scandir_nombres_acotado(ruta)
    return nombres


def _compilar_sdist(
    m: dict, etapa: str, python: str, corte: str, uv: str, al_progreso=None
) -> tuple[list[str], list[dict]]:
    """Baja, comprueba y compila a rueda los `sdist_permitidos`. Devuelve las opciones `--find-links` para el lock y la
    instalación, y lo compilado (para motores-instalados.json)."""
    permitidos = sdist_permitidos(m)
    if not permitidos:
        return [], []
    carpeta, ruedas = os.path.join(etapa, "sdist"), os.path.join(etapa, "ruedas-locales")
    os.makedirs(carpeta, exist_ok=True)
    os.makedirs(ruedas, exist_ok=True)
    hechos = []
    for p in permitidos:
        if al_progreso:
            al_progreso(f"compilando {p['paquete']} {p['version']} desde su sdist verificado")
        datos = _get_json(f"https://pypi.org/pypi/{p['paquete']}/{p['version']}/json")
        f = next(
            (
                x
                for x in datos.get("urls") or []
                if x.get("packagetype") == "sdist"
                and not x.get("yanked")
                and str((x.get("digests") or {}).get("sha256") or "").lower() == p["sha256"]
                and str(x.get("url") or "").startswith("https://files.pythonhosted.org/packages/")
            ),
            None,
        )
        if not f or not NOMBRE_SEGURO.fullmatch(str(f.get("filename") or "")):
            raise SinMotor(f"{p['paquete']} {p['version']}: PyPI no publica un sdist con el sha256 del registro")
        ruta = os.path.join(carpeta, f["filename"])
        _descargar(f["url"], ruta, p["sha256"], int(f.get("size") or 0))
        sdist_python_puro(ruta)
        antes = set(_nombres_directorio_acotado(ruedas))
        _correr(
            [
                uv,
                "build",
                "--quiet",
                "--wheel",
                "--out-dir",
                ruedas,
                "--python",
                python,
                "--exclude-newer",
                corte,
                ruta,
            ],
            cwd=carpeta,
            timeout=900,
        )
        nuevas = [n for n in sorted(set(_nombres_directorio_acotado(ruedas)) - antes) if n.endswith(".whl")]
        if len(nuevas) != 1 or not _RUEDA_PURA.search(nuevas[0]):
            raise SinMotor(
                f"{p['paquete']}: la compilación no dio una única rueda pura ({', '.join(nuevas) or 'ninguna'})"
            )
        with open(os.path.join(ruedas, nuevas[0]), "rb") as r:
            sha_rueda = hashlib.sha256(r.read()).hexdigest()
        hechos.append({**p, "rueda": nuevas[0], "sha256_rueda": sha_rueda})
    return ["--find-links", ruedas], hechos


_RE_VCS = re.compile(
    r"[A-Za-z0-9][A-Za-z0-9_.-]{0,80} @ git\+https://github\.com/"
    r"[A-Za-z0-9_.-]{1,80}/[A-Za-z0-9_.-]{1,80}@[0-9a-f]{40}\Z"
)


def comprobar_lock_rueda(texto: str, sha256_rueda: str) -> None:
    """El lock de una rueda de GitHub deja la rueda verificada, cada paquete de registro con hash y cada dependencia
    VCS fijada por commit de 40 caracteres. `--require-hashes` no admite VCS (oMLX usa forks por git), así que la
    instalación va con `--only-binary` y esta comprobación previa: nada de rangos ni URLs sueltas."""
    bloques, actual = [], None
    for linea in texto.splitlines():
        if not linea.strip() or linea.lstrip().startswith("#"):
            continue
        if linea[0].isspace() and actual is not None:
            actual.append(linea.strip())
        elif not linea[0].isspace():
            actual = [linea.strip()]
            bloques.append(actual)
    for bloque in bloques:
        cabecera = bloque[0]
        if cabecera.startswith("/") or cabecera.endswith(".whl"):
            if f"sha256:{sha256_rueda}" not in " ".join(bloque):
                raise SinMotor("la rueda verificada no es la que fija el lock; no se instala")
            continue
        if " @ " in cabecera:
            if not _RE_VCS.fullmatch(cabecera):
                raise SinMotor("el lock trae una dependencia directa no permitida; no se instala")
            continue
        if "==" not in cabecera:
            raise SinMotor("el lock no fija una versión exacta; no se instala")
        if not any(h.startswith("--hash=sha256:") for h in bloque[1:]):
            raise SinMotor("el lock tiene un paquete sin hash; no se instala")


def _rev_parse(carpeta: str) -> str:
    return _correr(["git", "-C", carpeta, "rev-parse", "HEAD"]).strip().lower()


def _fijar_commit_git(url: str, carpeta: str, commit: str) -> None:
    """Deja `carpeta` exactamente en `commit` (igual que clone_dep_at del setup.sh del port): si ya está en él,
    no se toca; si está en otro, es un estado previo incompatible y se aborta con motivo."""
    if os.path.isdir(carpeta):
        real = _rev_parse(carpeta)
        if real == commit:
            return
        raise SinMotor(f"{os.path.basename(carpeta)} está en {real[:12]} y no en el commit fijado {commit[:12]}")
    os.makedirs(carpeta)
    _correr(["git", "-c", "credential.helper=", "init", "--quiet", carpeta], timeout=60)
    git = ["git", "-c", "credential.helper=", "-c", "advice.detachedHead=false", "-C", carpeta]
    _correr([*git, "remote", "add", "origin", url], timeout=60)
    _correr([*git, "fetch", "--quiet", "--depth", "1", "origin", commit], timeout=900)
    _correr([*git, "checkout", "--quiet", "--detach", "FETCH_HEAD"], timeout=300)


def _preparar_setup(m: dict, info: dict, codigo: str, corte: str, al_progreso=None) -> dict:
    """instalación de TRELLIS-Silicon con el setup.sh fijado del port. Orden obligatorio:
    MetalToolchain comprobado (y descargado si falta), las cinco dependencias Metal precargadas en sus SHA
    (el script deja flotantes mtldiffrast y mtlgemm), TRELLIS.2 y utils3d en sus commits, y verificación
    `git rev-parse` de todos los pines antes y después. STRICT_METAL=1: sin el stack Metal no se instala,
    porque la ruta fallback no conserva el remesh y el cierre de agujeros y deja GLB con bordes abiertos."""
    origen = m.get("origen") or {}
    deps = origen.get("deps_metal") or []
    trellis2 = str(origen.get("trellis2_commit") or "")
    utils3d = str(origen.get("utils3d_commit") or "")
    for commit in [trellis2, utils3d] + [str(d.get("commit") or "") for d in deps]:
        if not re.fullmatch(r"[0-9a-f]{40}", commit):
            raise SinMotor(f"{m['nombre']}: el registro no fija un commit de 40 hexadecimales de sus dependencias")
    if al_progreso:
        al_progreso("comprobando el MetalToolchain")
    r = subprocess.run(["xcrun", "-f", "metal"], capture_output=True, text=True, timeout=60,
                       env=entorno_instalacion())
    if r.returncode != 0:
        if al_progreso:
            al_progreso("descargando el MetalToolchain de Xcode")
        d = subprocess.run(["xcodebuild", "-downloadComponent", "MetalToolchain"], capture_output=True,
                           text=True, timeout=3600, env=entorno_instalacion())
        if d.returncode != 0:
            raise SinMotor("no se pudo descargar el MetalToolchain: sin él la ruta fallback no conserva el remesh "
                           f"y el cierre de agujeros; {(d.stderr or d.stdout).strip()[-200:]}")
        r = subprocess.run(["xcrun", "-f", "metal"], capture_output=True, text=True, timeout=60,
                           env=entorno_instalacion())
        if r.returncode != 0:
            raise SinMotor("el MetalToolchain sigue sin resolver con xcrun -f metal; no se instala la ruta fallback")
    for dep in deps:
        commit = str(dep["commit"])
        if al_progreso:
            al_progreso(f"fijando {dep['repo']} en {commit[:8]}")
        _fijar_commit_git(f"https://github.com/{dep['repo']}.git",
                          os.path.join(codigo, "deps", str(dep["dir"])), commit)
        if _rev_parse(os.path.join(codigo, "deps", str(dep["dir"]))) != commit:
            raise SinMotor(f"{dep['repo']}: el commit clonado no es el fijado; no se instala")
    if al_progreso:
        al_progreso(f"instalando {m['nombre']} con setup.sh (entorno propio del port)")
    env = {**entorno_instalacion(), "TRELLIS2_COMMIT": trellis2, "STRICT_METAL": "1"}
    s = subprocess.run(["bash", str(origen["setup"])], cwd=codigo, capture_output=True, text=True,
                       timeout=7200, env=env)
    if s.returncode != 0:
        raise SinMotor(f"setup.sh falló ({(s.stderr or s.stdout).strip()[-300:]})")
    for dep in deps:
        carpeta = os.path.join(codigo, "deps", str(dep["dir"]))
        if _rev_parse(carpeta) != str(dep["commit"]):
            raise SinMotor(f"{dep['repo']}: quedó en otro commit después del setup.sh; no se instala")
    if _rev_parse(os.path.join(codigo, "TRELLIS.2")) != trellis2:
        raise SinMotor("TRELLIS.2: quedó en otro commit después del setup.sh; no se instala")
    if _rev_parse(os.path.join(codigo, "deps", "utils3d")) != utils3d:
        raise SinMotor("utils3d: quedó en otro commit después del setup.sh; no se instala")
    # El lock del port (requirements.lock) no lleva hashes y fija pillow 12.3.0, con 62 avisos OSV en la
    # decodificación de imágenes de terceros. Se instala el runtime desde el lock con hashes de la unidad
    # (pillow 13.0.0, 0 avisos) con --require-hashes en el .venv del port y se comprueba la versión.
    venv_py = os.path.join(codigo, ".venv", "bin", "python")
    lock = os.path.join(os.path.dirname(os.path.abspath(__file__)), "locks", "trellis-silicon.lock")
    if al_progreso:
        al_progreso("instalando el runtime desde el lock con hashes (pillow 13.0.0, 0 avisos OSV)")
    p = subprocess.run([_uv(), "pip", "install", "--python", venv_py, "--require-hashes", "-r", lock],
                       capture_output=True, text=True, timeout=3600, env=entorno_instalacion())
    if p.returncode != 0:
        raise SinMotor(f"el lock con hashes no se instaló en el entorno del port: {(p.stderr or p.stdout).strip()[-200:]}")
    v = subprocess.run([venv_py, "-I", "-c", "import PIL; print(PIL.__version__)"],
                       capture_output=True, text=True, timeout=60, env=entorno_instalacion())
    ver = v.stdout.strip()
    # La sonda cierra también si falla el proceso; un import de pillow roto no puede pasar el setup.
    if v.returncode != 0 or ver != "13.0.0":
        raise SinMotor(f"pillow instalado no es 13.0.0 (sonda rc={v.returncode}): {ver or (v.stderr or v.stdout).strip()[-200:]!r}")
    if al_progreso:
        al_progreso("verificando los pines del stack Metal")
    return {"commit": info.get("commit"), "corte": corte, "setup": origen["setup"],
            "deps_verificadas": len(deps) + 2, "lock_repo": "requirements.lock"}


def _instalar_nativo_release(m: dict, info: dict, etapa: str, nativo: dict, al_progreso=None) -> dict:
    """ACE Music: el programa nativo de un motor de Python que se publica como asset de la release de su etiqueta
    (acemusic). El registro debe fijar commit y SHA-256 por versión; el sidecar de la misma release solo confirma
    ese pin independiente, nunca lo sustituye. Solo se extrae el binario nombrado."""
    nombre = str(nativo.get("binario") or "")
    asset = str(nativo.get("asset") or "")
    repo = str((m.get("origen") or {}).get("repo") or "")
    version = str(info.get("version") or "")
    if not NOMBRE_SEGURO.fullmatch(nombre) or ".." in nombre or not asset or not NOMBRE_SEGURO.fullmatch(asset):
        raise SinMotor(f"{m.get('nombre', '')}: origen.binario_release con asset o binario no válidos; no se instala")
    if not version:
        raise SinMotor(f"{m.get('nombre', '')}: la versión no trae nombre; no se instala el programa nativo")
    # El guard de `instalar()` ya valida el pin; aquí se lee para compararlo con el sidecar de la release.
    fijado = (nativo.get("sha256_fijado") or {}).get(_sin_v(version))
    base = f"https://github.com/{repo}/releases/download/{version}/"
    try:
        req = urllib.request.Request(base + asset + ".sha256",
                                     headers={"User-Agent": "Mozilla/5.0 (compatible; RuntimeDownloader/1.0)"})
        with urllib.request.urlopen(req, timeout=60) as r:
            texto = r.read(4096).decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        raise SinMotor(f"{m.get('nombre', '')} {version}: la release no publica el sha256 de {asset} ({e.code}); "
                       "no se instala") from e
    publicado = texto.split()[0].lower() if texto.split() else ""
    if not re.fullmatch(r"[0-9a-f]{64}", publicado):
        raise SinMotor(f"{m.get('nombre', '')} {version}: el sha256 publicado de {asset} no es válido; no se instala")
    if fijado != publicado:
        raise SinMotor(f"{m.get('nombre', '')} {version}: el sha256 publicado de {asset} no coincide con el fijado "
                       "en el registro; no se instala")
    esperado = fijado
    if al_progreso:
        al_progreso(f"descargando el programa nativo {nombre} de la release {version}")
    try:
        _descargar(base + asset, os.path.join(etapa, asset), esperado, 0)
    except urllib.error.HTTPError as e:
        raise SinMotor(f"{m.get('nombre', '')} {version}: la release no trae {asset} ({e.code}); no se instala") from e
    import tarfile
    archivo = os.path.join(etapa, asset)
    with tarfile.open(archivo, "r:gz") as t:
        miembros = [m2 for m2 in t.getmembers() if m2.name == nombre]
        if len(miembros) != 1 or not miembros[0].isfile():
            raise SinMotor(f"{m.get('nombre', '')}: el paquete no trae el binario {nombre} único; no se instala")
        t.extract(miembros[0], etapa)
    os.unlink(archivo)
    ejecutable = os.path.join(etapa, nombre)
    os.chmod(ejecutable, os.stat(ejecutable).st_mode | 0o111)
    return {"nativo_version": version, "nativo_sha256": esperado}


def _traer_codigo(m: dict, origen: dict, info: dict, codigo: str, al_progreso=None) -> None:
    """El código de la etiqueta o del commit fijado en `codigo`, comprobado: con git o, si este Mac no lo tiene, sin él."""
    if not rutas.herramientas_desarrollo():
        if al_progreso:
            al_progreso(f"descargando {m['nombre']} {info['version']} (archivo del commit)")
        # Con un commit fijado el registro trae también su árbol: el código queda atado a lo que se revisó.
        fijado = str(origen.get("arbol") or "") if origen["tipo"] == "github-commit" else None
        descargar_codigo(origen["repo"], str(info.get("commit") or "").lower(), codigo, fijado)
        return
    if origen["tipo"] == "github-tag":
        if al_progreso:
            al_progreso(f"descargando {m['nombre']} {info['version']} (clon de la etiqueta)")
        _correr(
            [
                "git",
                "-c",
                "credential.helper=",
                "-c",
                "advice.detachedHead=false",
                "clone",
                "--quiet",
                "--depth",
                "1",
                "--branch",
                (origen.get("prefijo_etiqueta") or "") + info["version"],
                "--single-branch",
                f"https://github.com/{origen['repo']}.git",
                codigo,
            ],
            timeout=900,
        )
    else:  # un commit fijado (GitHub deja traer un commit por su sha)
        if al_progreso:
            al_progreso(f"descargando {m['nombre']} {info['version']} (commit fijado)")
        git = ["git", "-c", "credential.helper=", "-c", "advice.detachedHead=false", "-C", codigo]
        os.makedirs(codigo)
        _correr(["git", "-c", "credential.helper=", "init", "--quiet", codigo], timeout=60)
        _correr(
            [
                *git,
                "fetch",
                "--quiet",
                "--depth",
                "1",
                f"https://github.com/{origen['repo']}.git",
                str(info.get("commit") or ""),
            ],
            timeout=900,
        )
        _correr([*git, "checkout", "--quiet", "--detach", "FETCH_HEAD"], timeout=300)
    if al_progreso:
        al_progreso("verificando el commit de la etiqueta")
    real = _correr(["git", "-C", codigo, "rev-parse", "HEAD"]).strip().lower()
    if real != str(info.get("commit") or "").lower():
        raise SinMotor(
            f"el commit clonado ({real[:12]}) no es el de la etiqueta ({str(info.get('commit'))[:12]}); no se instala"
        )


def _instalar_servidor(m: dict, info: dict, etapa: str, al_progreso=None) -> dict:
    """Un programa que sirve su API con un servidor de Python del mismo repositorio (Atomic Engine). El paquete ya
    comprobado dice de qué commit sale: tiene que ser el de la etiqueta de su release. De ahí se trae el servidor y se
    resuelven sus dependencias."""
    servidor = m["origen"]["servidor"]
    try:
        with open(os.path.join(etapa, servidor["componente"]), encoding="utf-8") as f:
            compilacion = str(json.load(f).get("build_id") or "")
    except (OSError, ValueError, AttributeError) as e:
        raise SinMotor(f"{m['nombre']} {info['version']}: el paquete no dice de qué commit sale; no se instala") from e
    commit = compilacion.split("+", 1)[0]
    if not COMMIT.fullmatch(commit):
        raise SinMotor(f"{m['nombre']} {info['version']}: el paquete no dice de qué commit sale; no se instala")
    origen = {"tipo": "github-tag", "repo": m["origen"]["repo"], **servidor}
    datos = {**info, "version": _nombre_etiqueta(m["origen"], str(info["version"])), "commit": commit}
    extra = _instalar_entorno({**m, "origen": origen}, datos, etapa, al_progreso)
    codigo = os.path.join(etapa, servidor["carpeta"])
    for nombre in os.listdir(codigo):   # del repositorio solo se queda el servidor
        if nombre not in servidor["conserva"]:
            ruta = os.path.join(codigo, nombre)
            shutil.rmtree(ruta) if os.path.isdir(ruta) and not os.path.islink(ruta) else os.unlink(ruta)
    return extra


def _carpeta_en_uso(m: dict, base: str) -> str:
    """Dónde vive la versión que se usa ahora: la activa del registro o, si aún no hay ninguna, la que se instaló por fuera de
    él (`binario_legado`). Sin mirar esa, todo aviso parecía nuevo y el motor se quedaba retenido para siempre."""
    actual, legado = os.path.join(base, "actual"), m.get("binario_legado")
    if os.path.isdir(actual) or not isinstance(legado, str):
        return actual
    ruta = ruta_registro(legado)
    return ruta.split("/actual/", 1)[0] + "/actual" if "/actual/" in ruta else os.path.dirname(os.path.dirname(ruta))


def _comprobar_avisos_lock(m: dict, info: dict, base: str, etapa: str, extra: dict, *, actualizar: bool,
                           aceptados: list[str] | None = None) -> None:
    """El entorno resuelto se comprueba en OSV antes de activarlo; sin red o sin OSV se sigue y se anota. Una
    actualización de un motor sano no pasa si añade avisos que la versión instalada no tenga, salvo los que la persona haya
    visto y aceptado (`aceptados`); sin una versión sana no hay nada que proteger: se instala y el aviso queda en su ficha."""
    try:
        with open(os.path.join(etapa, "requisitos.lock"), encoding="utf-8") as f:
            nuevo = f.read()
    except OSError:
        nuevo = ""
    instalado = avisos_seguridad.lock_instalado(_carpeta_en_uso(m, base)) if actualizar else ""
    continuar, motivo, avisos = avisos_seguridad.comprobar_lock(nuevo, actualizar=actualizar, instalado=instalado)
    # Splash nunca se retiene por OSV: los avisos se anotan para que la persona los vea.
    if not continuar and m.get("nombre") != "Splash":
        if not avisos:   # no se pudo comparar con la instalada: no se sabe nada malo de la nueva
            raise Aplazada(idioma.texto("motor_aviso_version", nombre=m["nombre"], version=info["version"], motivo=motivo))
        if not set(avisos_seguridad.identificadores(avisos)) <= set(aceptados or []):
            raise AvisosSinArreglo(idioma.texto("motor_aviso_version", nombre=m["nombre"], version=info["version"],
                                                motivo=f"{motivo} ({'; '.join(avisos)})"), avisos)
        continuar, motivo, avisos = avisos_seguridad.comprobar_lock(nuevo, actualizar=False)
    # Splash no se retiene aunque OSV tenga avisos: la revisión queda hecha en cuanto la fuente responde.
    if not motivo or avisos:
        extra["avisos_revision_s"] = int(time.time())
    if avisos:
        extra["avisos"] = avisos
        extra["avisos_detalle"] = avisos_seguridad.detalles_de_avisos(avisos)
    if motivo:
        previa = extra.get("aviso_seguridad")
        extra["aviso_seguridad"] = f"{previa}; {motivo}" if previa else motivo


def _instalar_entorno(m: dict, info: dict, etapa: str, al_progreso=None) -> dict:
    """Motor que es un proyecto de Python (ComfyUI desde su etiqueta; MFLUX desde su rueda de PyPI) en un entorno propio y
    reubicable dentro de la etapa. Las dependencias salen de un lock con hashes: el que fija el propio registro
    (`origen.lock_referencia`) o, si no lo hay, uno resuelto con un corte de fecha fijo (`corte`, parte de la huella de
    `motor instalar`). Se instala con `--require-hashes` y solo ruedas; una rueda de GitHub (oMLX) es la excepción: sus
    dependencias VCS por git se compilan y el lock se valida aparte (`comprobar_lock_rueda`). Devuelve lo que se anota
    en motores-instalados.json."""
    origen = m.get("origen") or {}
    uv, python = _uv(), origen.get("python_binario") or PYTHON_ENTORNOS
    corte = str(info.get("corte") or time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", corte):
        raise SinMotor("corte de fecha de las dependencias no válido")
    lock_reg = lock_del_registro(m)  # falla cerrado si la ruta no vale o el archivo no está en el árbol
    if origen.get("tipo") in ("github-tag", "github-commit"):
        codigo = os.path.join(etapa, origen.get("carpeta") or m["nombre"])
        _traer_codigo(m, origen, info, codigo, al_progreso)
        if origen.get("setup"):
            # TRELLIS-Silicon se instala con su propio setup.sh (fijado e idempotente): el gestor
            # no crea un segundo entorno; el del port es el medido. MetalToolchain y pines Metal antes y después.
            return _preparar_setup(m, info, codigo, corte, al_progreso)
        lock_repo = str(origen.get("lock") or "")
        if lock_repo:
            # El repo trae su propio uv.lock; se exporta con --frozen y se instala con sus hashes.
            if not NOMBRE_SEGURO.fullmatch(lock_repo) or ".." in lock_repo:
                raise SinMotor("lock no válido en el registro")
            if not os.path.isfile(os.path.join(codigo, lock_repo)):
                raise SinMotor(f"la etiqueta no trae {lock_repo}")
            requisitos = None
        elif origen.get("requisitos_lista"):
            # La lista del registro (fijada) en lugar del archivo del repo (Seed-VC pide torch nightly).
            requisitos = os.path.join(etapa, "requisitos.in")
            with open(requisitos, "w", encoding="utf-8") as f:
                f.write("".join(f"{linea}\n" for linea in requisitos_lista(m)))
        else:
            requisitos = os.path.join(codigo, origen.get("requisitos") or "requirements.txt")
            if not os.path.isfile(requisitos):
                raise SinMotor(f"la etiqueta no trae {origen.get('requisitos') or 'requirements.txt'}")
    elif origen.get("formato") == "rueda":
        # Una rueda publicada en la release de GitHub (oMLX), no en PyPI. Se descarga y se verifica por el
        # digest de la release y entra al lock como ruta local: sus dependencias se resuelven con hashes.
        if origen.get("tipo") != "github-release" or not str(info.get("asset") or "").endswith(".whl"):
            raise SinMotor("una rueda de entorno solo se admite como asset .whl de una release de GitHub")
        if al_progreso:
            al_progreso(f"descargando {m['nombre']} {info['version']} (rueda de la release)")
        rueda = os.path.join(etapa, "rueda", info["asset"])
        os.makedirs(os.path.dirname(rueda))
        _descargar(info["url"], rueda, info["sha256"], info["tam"])
        if al_progreso:
            al_progreso("comprobando la huella del paquete")
        requisitos = os.path.join(etapa, "requisitos.in")
        with open(requisitos, "w", encoding="utf-8") as f:
            f.write(f"{rueda}\n")
    else:
        esperado = _digest_esperado_pypi(m, origen, info)  # falla cerrado si el pin del registro no cuadra
        attestacion_pep740_esperada(origen, m["nombre"])  # valida el registro antes de descargar nada
        if al_progreso:
            al_progreso(f"descargando {m['nombre']} {info['version']} (rueda de PyPI)")
        rueda = os.path.join(etapa, "rueda", info["asset"])
        os.makedirs(os.path.dirname(rueda))
        _descargar(info["url"], rueda, esperado, info["tam"])
        if al_progreso:
            al_progreso("comprobando la huella del paquete")
        _verificar_attestacion_pypi(m, origen, rueda, al_progreso)
        requisitos = os.path.join(etapa, "requisitos.in")
        with open(requisitos, "w", encoding="utf-8") as f:
            f.write("".join(f"{linea}\n" for linea in requisitos_pypi(m, info["version"])))
    if al_progreso:
        al_progreso("compilando el entorno: dependencias con hashes, solo ruedas")
    venv = os.path.join(etapa, ".venv")
    _correr([uv, "venv", "--quiet", "--relocatable", "--python", python, venv], timeout=300)
    lock = os.path.join(etapa, "requisitos.lock")
    enlaces, compilados, notas_seguridad = [], [], []
    # `corregidos`: dependencias con avisos que el motor aún no deja subir y que se han probado con él.
    corregidos = list(origen.get("corregidos") or [])
    if lock_reg:
        # El lock con hashes que fija el registro es el entorno medido. No se resuelve nada nuevo: se comprueba que es
        # coherente con `requisitos_lista` y se instala tal cual, para que lo medido sea lo instalado.
        if al_progreso:
            al_progreso("usando el lock con hashes que fija el registro")
        with open(lock_reg, encoding="utf-8") as f:
            original = f.read()
        lock_cumple_requisitos(leer_lock(original), requisitos_lista(m))
        with open(lock, "w", encoding="utf-8") as f:
            f.write(original)
        marcas = ["--require-hashes", "--only-binary", ":all:"]
        _correr(
            [
                uv,
                "pip",
                "install",
                "--quiet",
                *marcas,
                "--python",
                os.path.join(venv, "bin", "python"),
                "-r",
                lock,
            ],
            timeout=3600,
        )
        if origen.get("tipo") == "pypi" or origen.get("formato") == "rueda":
            shutil.rmtree(os.path.join(etapa, "rueda"), ignore_errors=True)
        return {
            "commit": info.get("commit"),
            "corte": corte,
            "lock_registro": os.path.basename(lock_reg),
            "lock_sha256": hashlib.sha256(original.encode("utf-8")).hexdigest(),
            "paquetes": len(leer_lock(original)),
        }
    if origen.get("lock"):
        # El uv.lock del repo, exportado con --frozen, ya trae versiones y hashes de cada plataforma.
        if al_progreso:
            al_progreso("exportando el lock del repo con sus hashes")
        def exportar(*modo: str) -> str:
            _correr([uv, "export", *modo,
                     *[arg for extra in sorted(origen.get("extras") or []) for arg in ("--extra", extra)],
                     "--no-dev", "--no-emit-project", "--no-emit-local", "--format", "requirements-txt",
                     "--python", os.path.join(venv, "bin", "python"), "-o", lock], cwd=codigo, timeout=900)
            with open(lock, encoding="utf-8") as f:
                return f.read()

        texto_lock = exportar("--frozen")
        if not texto_lock.strip() or "--hash=sha256:" not in texto_lock:
            raise SinMotor("el lock del repo no trae hashes; no se instala")
        # Un lock de hace meses fija versiones con avisos ya corregidos: solo esas se mueven, hasta donde los requisitos
        # del propio proyecto permiten. Si no se puede, vale el suyo.
        if con_aviso := avisos_seguridad.paquetes_con_aviso(texto_lock):
            try:
                texto_lock = exportar("--exclude-newer", corte,
                                      *[arg for nombre in con_aviso for arg in ("--upgrade-package", nombre)])
                if "--hash=sha256:" not in texto_lock:
                    raise SinMotor("el lock corregido no trae hashes")
            except SinMotor:
                texto_lock = exportar("--frozen")
    else:
        # oMLX declara dependencias por git (forks con commit fijo). `--only-binary` impide compilar esos sdists,
        # así que en una rueda se resuelve el lock sin él; la integridad la comprueba `comprobar_lock_rueda` (rueda
        # verificada, paquetes con hash y cada VCS atado a su commit).
        solo_ruedas = [] if origen.get("formato") == "rueda" else ["--only-binary", ":all:"]
        enlaces, compilados = _compilar_sdist(m, etapa, os.path.join(venv, "bin", "python"), corte, uv, al_progreso)

        # uv parte de las versiones que ya hay en su archivo de salida. `mover_conjunto` es el intento de cambiarlas,
        # que solo se hace con un modelo con el que probar el resultado (`motores.actualizar`).
        # Sin OSV no se mueve nada por seguridad: `_comprobar_avisos_lock` mira el resultado antes de activarlo y lo apunta.
        conjunto = "" if info.get("mover_conjunto") else conjunto_probado(m, etapa)
        if conjunto:
            with open(lock, "w", encoding="utf-8") as f:
                f.write(conjunto)
        mover = [arg for nombre in avisos_seguridad.paquetes_con_aviso(conjunto)
                 for arg in ("--upgrade-package", nombre)] if conjunto else []

        def compilar(entrada: str, excluir=()) -> str:
            excluye = [*mover]
            if excluir:
                ruta_excluye = os.path.join(etapa, "excluir.txt")
                with open(ruta_excluye, "w", encoding="utf-8") as f:
                    f.write("".join(f"{nombre}\n" for nombre in excluir))
                excluye += ["--excludes", ruta_excluye]
            if corregidos:
                ruta_corregidos = os.path.join(etapa, "corregidos.txt")
                with open(ruta_corregidos, "w", encoding="utf-8") as f:
                    f.write("".join(f"{linea}\n" for linea in corregidos))
                excluye += ["--overrides", ruta_corregidos]
            _correr(
                [
                    uv,
                    "pip",
                    "compile",
                    "--quiet",
                    "--generate-hashes",
                    *solo_ruedas,
                    *excluye,
                    "--exclude-newer",
                    corte,
                    *enlaces,
                    "--python",
                    os.path.join(venv, "bin", "python"),
                    "--no-header",
                    "-o",
                    lock,
                    entrada,
                ],
                timeout=900,
            )
            with open(lock, encoding="utf-8") as f:
                return f.read()

        # `excluye`: paquetes que el motor declara y que Brida no usa.
        fuera = list(origen.get("excluye") or [])
        texto_lock = compilar(requisitos, fuera)
        # La sustitución se decide sobre el entorno resuelto (el lock con hashes), no sobre los requisitos pedidos.
        with open(requisitos, encoding="utf-8") as f:
            pedidos = [linea.strip() for linea in f if linea.strip() and not linea.lstrip().startswith("#")]
        nuevos, excluir, notas = avisos_seguridad.sustituir(pedidos, texto_lock)
        notas_seguridad.extend(notas)
        if nuevos is not None:
            requisitos = os.path.join(etapa, "requisitos.sustituto.in")
            with open(requisitos, "w", encoding="utf-8") as f:
                f.write("".join(f"{linea}\n" for linea in nuevos))
            texto_lock = compilar(requisitos, [*fuera, *excluir])
        if origen.get("requisitos_lista"):
            # Lo resuelto tiene que cumplir lo que el registro declara; si no, no se instala nada.
            lock_cumple_requisitos(leer_lock(texto_lock), requisitos_lista(m))
        if origen.get("tipo") == "pypi":
            # La rueda del propio motor tiene que ser la que se verificó arriba (mismo sha256 que publica PyPI).
            bloque = re.search(
                rf"(?ms)^{re.escape(origen['paquete'])}=={re.escape(info['version'])}\b.*?(?=^\S|\Z)", texto_lock
            )
            if not bloque or f"sha256:{info['sha256']}" not in bloque.group(0):
                raise SinMotor("el lock no fija la rueda verificada del motor; no se instala")
        elif origen.get("formato") == "rueda":
            comprobar_lock_rueda(texto_lock, info["sha256"])
    marcas = ["--require-hashes", "--only-binary", ":all:"] if origen.get("formato") != "rueda" else []
    if corregidos:   # el lock ya está completo, y uv rechazaría lo que el motor no admite
        marcas.append("--no-deps")
    _correr(
        [
            uv,
            "pip",
            "install",
            "--quiet",
            *marcas,
            *enlaces,
            "--python",
            os.path.join(venv, "bin", "python"),
            "-r",
            lock,
        ],
        timeout=3600,
    )
    if origen.get("tipo") == "pypi" or origen.get("formato") == "rueda":
        shutil.rmtree(os.path.join(etapa, "rueda"), ignore_errors=True)
    resultado = {
        "commit": info.get("commit"),
        "corte": corte,
        "lock_sha256": hashlib.sha256(texto_lock.encode("utf-8")).hexdigest(),
        "paquetes": sum(1 for linea in texto_lock.splitlines() if re.match(r"^[A-Za-z0-9]", linea)),
        **({"sdist_compilados": compilados} if compilados else {}),
    }
    if notas_seguridad:
        resultado["aviso_seguridad"] = "; ".join(notas_seguridad)
    return resultado
