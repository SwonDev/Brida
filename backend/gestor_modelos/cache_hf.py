"""Qué hay detrás de cada archivo de la caché de Hugging Face. Es el único sitio que sigue sus enlaces.

    models--org--repo/snapshots/<revisión>/<archivo>  →  models--org--repo/blobs/<etag>
    models--org--repo/blobs/<etag>                    →  blobs/<xx>/<hash de Xet>      (almacén común, entre repositorios)

El segundo salto solo existe en los archivos que `huggingface_hub` guarda una vez para todos los repositorios. Por eso hay
dos nombres que no se pueden confundir: el del blob del repositorio dice de quién es el archivo y, si es LFS, su sha256; el
del almacén común identifica el contenido con otro cálculo y no es un sha256. El tamaño y el inodo son los del final.
"""
from __future__ import annotations

import contextlib
import json
import os
import re
import stat
from dataclasses import dataclass

from . import bibliotecas, rutas, util

_REPO = r"(?:models|datasets|spaces|kernels)--[^/]+"
_BLOB = re.compile(rf"(?P<repo>(?P<hub>.+)/{_REPO})/blobs/[^/]+\Z", re.S)
_COMUN = re.compile(r"(?P<hub>.+)/blobs/(?P<xx>[0-9a-f]{2})/(?P=xx)[0-9a-f]{62}\Z", re.S)
_INSTANTANEA = re.compile(rf".+/{_REPO}/snapshots/[^/]+/.+\Z", re.S)
_SHA256 = re.compile(r"[0-9a-f]{64}\Z")
_MAX_SALTOS = 8
REFERENCIAS, CERROJO = ".refs", ".lock"   # lo que `huggingface_hub` guarda junto a cada blob común


@dataclass(frozen=True)
class Blob:
    """El archivo de un repositorio. `real` puede no existir: es donde estaría su contenido."""
    repo_dir: str
    ruta: str                   # repo_dir/blobs/<etag>
    real: str                   # `ruta` o, si es un enlace, el blob común
    instantanea: str | None     # por qué archivo de una instantánea se llegó, si se pasó por alguno

    @property
    def comun(self) -> bool:
        return self.real != self.ruta

    @property
    def sha256(self) -> str | None:
        nombre = os.path.basename(self.ruta)
        return nombre if _SHA256.match(nombre) else None


def _lexica(ruta: str) -> str:
    """La carpeta, resuelta; el último tramo, tal cual: es el que puede ser un enlace que interesa."""
    return os.path.join(os.path.realpath(os.path.dirname(os.path.abspath(ruta))), os.path.basename(ruta))


def _salto(enlace: str) -> str:
    return _lexica(os.path.join(os.path.dirname(enlace), os.readlink(enlace)))


def _blob(ruta: str, instantanea: str | None = None) -> Blob | None:
    m = _BLOB.match(ruta)
    if not m:   # de una carpeta que usa el almacén común sin ser un repositorio conocido
        return None
    if not os.path.islink(ruta):
        return Blob(m["repo"], ruta, ruta, instantanea)
    destino = _salto(ruta)
    comun = _COMUN.match(destino)
    if not comun or comun["hub"] != m["hub"] or os.path.islink(destino):
        return None
    return Blob(m["repo"], ruta, destino, instantanea)


def es_repo(nombre: str) -> bool:
    """Si una carpeta de la caché se llama como un repositorio, del tipo que sea."""
    return bool(re.fullmatch(_REPO, nombre))


def nombra_comun(ruta: str) -> bool:
    """Si la ruta tiene la forma de un blob del almacén común, y no la de su cerrojo, sus referencias o la marca del
    almacén. No toca el disco."""
    m = _COMUN.match(ruta)
    return bool(m) and not es_repo(os.path.basename(m["hub"]))


def es_comun(ruta: str) -> bool:
    return nombra_comun(_lexica(ruta))


def _seguir(ruta: str) -> tuple[str | None, str | None]:
    """(blob del repositorio o blob común en el que acaba una ruta, archivo de la instantánea por el que pasó)."""
    actual, instantanea = _lexica(ruta), None
    for _ in range(_MAX_SALTOS):
        if _BLOB.match(actual) or es_comun(actual):
            return actual, instantanea
        if _INSTANTANEA.match(actual):
            instantanea = actual
        if not os.path.islink(actual):
            break
        actual = _salto(actual)
    return None, instantanea


def blob_de(ruta: str) -> Blob | None:
    """El blob al que lleva una ruta, venga de donde venga: una instantánea, una carpeta enlazada a ella o un enlace de otra
    biblioteca. None si no es de la caché o la cadena no tiene la forma de siempre."""
    try:
        final, instantanea = _seguir(ruta)
        if final is None:
            return None
        if _BLOB.match(final):
            return _blob(final, instantanea)
        # Un enlace directo al almacén común: vale cualquiera de los repositorios que lo usan, el contenido es el mismo.
        return next((b for b in map(_blob, usos(final)) if b), None)
    except (OSError, ValueError):
        return None


def sha256_de(ruta: str) -> str | None:
    """El sha256 publicado de un archivo LFS de la caché. None si no consta: entonces solo vale calcularlo."""
    blob = blob_de(ruta)
    return blob.sha256 if blob else None


def real_de_instantanea(ruta: str, repo_dir: str) -> str | None:
    """El archivo que se abre al leer uno de la instantánea de ese repositorio. Solo admite el propio archivo, su blob o,
    detrás de él, el blob común: otro destino, un salto más o una carpeta enlazada dan None."""
    repo, actual = os.path.realpath(repo_dir), _lexica(ruta)
    if not actual.startswith(repo + "/snapshots/"):
        return None
    if not os.path.islink(actual):
        return actual
    destino = _salto(actual)
    m = _BLOB.match(destino)
    blob = _blob(destino) if m and m["repo"] == repo else None
    return blob.real if blob else None


def comunes_en_uso(hub: str) -> dict[str, list[str]]:
    """{blob común: blobs de repositorio que lo enlazan} de esa caché y de las de todas las bibliotecas conectadas. Cuenta
    cualquier carpeta con `blobs`, también las de un tipo de repositorio que aún no se conoce. Lanza `OSError` si algo no se
    puede leer."""
    res: dict[str, list[str]] = {}
    otras = (os.path.realpath(h) for h in bibliotecas.hubs() if rutas.es_directorio_acotado(h) == rutas.SI)
    for cache in dict.fromkeys((os.path.realpath(hub), *otras)):
        for repo in sorted(os.listdir(cache)):
            blobs = os.path.join(cache, repo, "blobs")
            if not os.path.lexists(blobs):
                continue
            with os.scandir(blobs) as entradas:
                for enlace in sorted(e.path for e in entradas if e.is_symlink()):
                    if _COMUN.match(destino := _salto(enlace)):
                        res.setdefault(destino, []).append(enlace)
    return res


def usos(comun: str) -> list[str]:
    """Los blobs de repositorio que enlazan ese blob común. El `.refs` de `huggingface_hub` no basta: solo es una pista."""
    comun = _lexica(comun)
    return comunes_en_uso(_COMUN.match(comun)["hub"]).get(comun, [])


def repos_de(ruta: str) -> set[str]:
    """Las carpetas de los repositorios que necesita una ruta: la suya o, si va directa a un blob común, las que lo usan.
    Lanza `OSError` si eso no se puede saber."""
    final = _seguir(ruta)[0]
    if final and not _BLOB.match(final):
        try:
            return {os.path.dirname(os.path.dirname(u)) for u in usos(final)}
        except FileNotFoundError:   # un enlace roto a una caché que ya no está
            return set()
    m = re.match(rf"(.+?/{_REPO})(?:/|\Z)", final or os.path.realpath(ruta), re.S)
    return {m[1]} if m else set()


def repo_de(ruta: str) -> str | None:
    """El nombre `org/modelo` del repositorio del que sale un archivo o una carpeta, o None si no es de la caché."""
    try:
        repos = repos_de(ruta)
    except OSError:
        return None
    nombres = sorted(n for r in repos if (n := os.path.basename(r)).startswith("models--"))
    return nombres[0].removeprefix("models--").replace("--", "/", 1) if nombres else None


def _archivos(carpeta: str):
    """Los archivos y enlaces que hay bajo una carpeta, sin seguir ninguno. Lanza `OSError` si no se puede leer entera."""
    def fallo(error: OSError) -> None:
        raise error
    for actual, carpetas, nombres in os.walk(carpeta, onerror=fallo):
        yield from (os.path.join(actual, n) for n in nombres)
        yield from (ruta for n in carpetas if os.path.islink(ruta := os.path.join(actual, n)))


def blobs_de(carpeta: str) -> set[str]:
    """Los blobs del repositorio a los que llevan los archivos de una carpeta. Lanza `OSError` si no se puede leer entera."""
    return {blob for ruta in _archivos(carpeta) if (blob := _seguir(ruta)[0]) and _BLOB.match(blob)}


def _enlaces_de_imagen() -> list[tuple[str | None, str | None]]:
    """Adónde llevan los enlaces de las carpetas de imagen de todas las bibliotecas, como los da `_seguir`. Lanza `OSError` si
    alguna no se puede leer entera, también si su disco no está."""
    bibliotecas.exigir_todas()
    carpetas = dict.fromkeys(b.imagen for b in bibliotecas.todas() if os.path.lexists(b.imagen))
    return [_seguir(ruta) for carpeta in carpetas for ruta in _archivos(carpeta) if os.path.islink(ruta)]


def desde_imagen() -> set[str]:
    """Los blobs comunes que la carpeta de imagen de alguna biblioteca enlaza directamente, sin pasar por un repositorio.
    Lanza `OSError` si no se puede saber."""
    return {final for final, _ in _enlaces_de_imagen() if final and es_comun(final)}


def solo_de(instantanea: str) -> set[str]:
    """Los blobs del repositorio que no enlaza ninguna otra de sus revisiones. Lanza `OSError` si no se puede saber."""
    carpeta = os.path.realpath(instantanea)
    revisiones = os.path.dirname(carpeta)
    otras = (os.path.join(revisiones, r) for r in os.listdir(revisiones) if r != os.path.basename(carpeta))
    return blobs_de(carpeta).difference(*map(blobs_de, otras))


def abre_imagen(instantanea: str) -> bool:
    """Si la carpeta de imagen de alguna biblioteca abre algo que se iría con esa revisión: un archivo suyo o un blob que no
    enlaza ninguna otra. Lanza `OSError` si no se puede saber."""
    carpeta, solo_suyos = os.path.realpath(instantanea), solo_de(instantanea)
    return any(final in solo_suyos or (archivo or "").startswith(carpeta + os.sep) for final, archivo in _enlaces_de_imagen())


def _del_catalogo() -> set[str]:
    """Los blobs comunes a los que lleva directamente un modelo dado de alta: por su ruta o por un enlace puesto a mano, suelto
    o dentro de su carpeta. Lanza `OSError` si el catálogo o alguno de esos modelos no se puede leer."""
    from . import gestion
    pesos = set()
    for catalogo in (rutas.CATALOGO, rutas.OVERRIDES):
        try:
            with open(catalogo, encoding="utf-8") as f:
                datos = json.load(f)
        except FileNotFoundError:
            continue
        except ValueError as e:
            raise OSError(f"{catalogo}: {e}") from e
        modelos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
        for spec in modelos.values() if isinstance(modelos, dict) else []:
            nombradas = [os.path.expanduser(v) for _, v in gestion._referencias(spec)] if isinstance(spec, dict) else []
            pesos |= {trozo for v in nombradas for trozo in gestion._partes(v) if trozo == v or os.path.lexists(trozo)}
    sal = set()
    for ruta in pesos:
        if rutas.inaccesible(ruta):
            raise OSError(f"{ruta} no responde")
        if not os.path.isdir(ruta):
            archivos = [ruta]
        else:   # lo que hay dentro de un repositorio ya cuenta por sus enlaces
            archivos = [] if repos_de(ruta) else _archivos(os.path.realpath(ruta))
        sal |= {final for a in archivos if (a == ruta or os.path.islink(a)) and (final := _seguir(a)[0]) and es_comun(final)}
    return sal


def enlazados_desde_fuera() -> set[str]:
    """Los blobs comunes que usa algo que no es un repositorio de la caché. Lanza `OSError` si no se puede saber."""
    return desde_imagen() | _del_catalogo()


def faltan(carpeta: str) -> dict[str, str]:
    """{blob común que ya no está: archivo de la instantánea que lo necesita} de un repositorio o una de sus carpetas."""
    if not os.path.isdir(carpeta):
        return {}
    return {b.real: os.path.basename(b.instantanea) for ruta in _archivos(carpeta)
            if (b := blob_de(ruta)) and b.comun and b.instantanea and not os.path.lexists(b.real)}


def comunes_de(repo_dir: str) -> set[str]:
    """Los blobs comunes que enlaza un repositorio."""
    blobs = os.path.join(repo_dir, "blobs")
    nombres = os.listdir(blobs) if os.path.isdir(blobs) else []
    return {b.real for n in nombres if (b := blob_de(os.path.join(blobs, n))) and b.comun}


def exclusivos(repo_dir: str) -> list[str]:
    """Los blobs comunes que se quedarían sin nadie que los usara al quitar ese repositorio."""
    suyos = {c for c in comunes_de(repo_dir) if os.path.lexists(c)}
    if not suyos:
        return []
    repo = os.path.realpath(repo_dir)
    usados, fuera = comunes_en_uso(os.path.dirname(repo)), enlazados_desde_fuera()
    return sorted(c for c in suyos - fuera if all(os.path.dirname(os.path.dirname(u)) == repo for u in usados.get(c, [])))


@contextlib.contextmanager
def libre(comun: str):
    """Toma el cerrojo con el que `huggingface_hub` publica y enlaza ese blob, y dice si ya no lo usa nadie. Lo que no se
    puede comprobar cuenta como en uso."""
    comun = _lexica(comun)
    try:
        cerrojo = util.cerrojo(comun + CERROJO, no_seguir=True)
        cerrojo.__enter__()
    except OSError:
        yield False
        return
    try:
        try:
            sin_uso = es_comun(comun) and not usos(comun) and comun not in enlazados_desde_fuera()
        except OSError:
            sin_uso = False
        yield sin_uso
    finally:
        cerrojo.__exit__(None, None, None)


def olvidar_referencias(comun: str) -> None:
    """Quita la lista de referencias de un blob común que ya no está."""
    if not os.path.lexists(comun):
        with contextlib.suppress(FileNotFoundError):
            os.unlink(comun + REFERENCIAS)


def liberar(comun: str) -> int:
    """Borra un blob común si ya no lo usa nadie. Devuelve los bytes que ocupaba, o 0 si se conserva."""
    if not os.path.lexists(comun):
        return 0
    with libre(comun) as sin_uso:
        try:
            st = os.lstat(comun)
            if not sin_uso or not stat.S_ISREG(st.st_mode):
                return 0
            os.unlink(comun)
        except OSError:
            return 0
        olvidar_referencias(comun)
        return st.st_blocks * 512


def retirar(blob: str) -> list[str]:
    """Borra un blob de un repositorio y, si era el último que usaba su blob común, también ese. Devuelve lo borrado."""
    comun = os.path.realpath(blob) if os.path.islink(blob) else None
    os.unlink(blob)
    borrados = [blob]
    if comun and es_comun(comun) and os.path.lexists(comun):
        liberar(comun)
        borrados += [] if os.path.lexists(comun) else [comun]
    return borrados


def retirar_sueltos(repo_dir: str, candidatos: set[str]) -> list[str]:
    """Retira, de esos blobs del repositorio, los que ya no enlaza ninguna de sus instantáneas."""
    repo = os.path.realpath(repo_dir)
    sueltos = {b for b in candidatos if os.path.dirname(b) == os.path.join(repo, "blobs") and os.path.lexists(b)}
    return [r for b in sorted(sueltos - blobs_de(os.path.join(repo, "snapshots"))) for r in retirar(b)]


def sustituir(ruta: str, nuevo: str) -> None:
    """Pone `nuevo`, ya comprobado contra el nombre de ese blob del repositorio, en el sitio de su contenido. En el almacén
    común vale para todos los repositorios que lo enlazan, así que solo se escribe ahí si todos esperan lo mismo; si no, o si
    no se puede saber, el repositorio se queda con su propia copia y el blob común no se toca."""
    blob = blob_de(ruta)
    if not blob or not blob.comun:
        os.replace(nuevo, ruta)
        return
    os.chmod(nuevo, 0o444)   # como los deja `huggingface_hub`: nadie escribe encima de lo que comparten varios
    with util.cerrojo(blob.real + CERROJO, no_seguir=True):
        try:
            bibliotecas.exigir_todas()
            de_todos = all(os.path.basename(u) == os.path.basename(blob.ruta) for u in usos(blob.real))
        except OSError:
            de_todos = False
        os.replace(nuevo, blob.real if de_todos else blob.ruta)
