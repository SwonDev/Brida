"""Quién usa cada archivo de un modelo desde fuera de la caché que lo guarda. Es lo que se mira antes de ofrecer un borrado y
otra vez justo antes de hacerlo.

Un modelo puede estar montado en una carpeta con enlaces: cada trozo a una revisión distinta del mismo repositorio, la visión
a otra y el borrador a otro repositorio. El catálogo solo nombra el primer trozo, así que aquí se sigue todo lo que se abre con
él: sus demás trozos, lo que hay en su carpeta y en las vecinas, y las que preparan los motores. Se compara siempre el
archivo (disco e inodo), y no su nombre: así se reconocen un enlace duro y una misma ruta escrita de otra forma. También
cuenta cada sitio por el que se pasa: quitar la revisión que atraviesa un enlace lo rompe aunque su contenido siga en otra.

Lo que no se puede leer lanza `OSError`: quien pregunta no ofrece nada.
"""
from __future__ import annotations

import codecs
import contextlib
import errno
import json
import mmap
import os
import plistlib
import re
import stat
import subprocess
import threading
import time
import unicodedata
from collections import defaultdict
from collections.abc import Iterable, Iterator
from dataclasses import dataclass
from urllib.parse import unquote

from . import bibliotecas, cache_hf, idioma, lmstudio, permiso_macos, rutas
from .tabla_procesos import ruta_lsof, salida_ps

Inodo = tuple[int, int]

_MAX_SALTOS = 16
_MAX_CONFIGURACION = 1 << 20
_MAX_RUTA = 4096
_LSOF_A_LA_VEZ = 400
_PLAZO_S = 60
_HONDO = 3        # carpetas que se bajan dentro de la de un modelo: `m/ngram/tabla.gguf`
_DE_MODELO = {"config.json", "model_index.json"}
# Sin pesos dentro. `archive-v0` son los paquetes de Python que uv guarda desempaquetados.
_PROGRAMAS = {".venv", "venv", "site-packages", "node_modules", ".git", "__pycache__", "archive-v0"}
# macOS las guarda en la raíz de cada disco y no deja leerlas a nadie. Lo tirado a la Papelera ya no lo usa nada.
_DE_MACOS = {".Trashes", ".Trash", ".fseventsd", ".Spotlight-V100", ".DocumentRevisions-V100", ".TemporaryItems"}
_NO_SE_BAJA = _PROGRAMAS | _DE_MACOS
_PERSONALES = ("Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Library")
_SIN_MODELOS = {"usr", "bin", "sbin", "dev", "etc", "cores", "System"}
_INICIO = re.compile(r"(?<![\w.])~/|/(?:%s)/" % "|".join(
    [*(re.escape(n) for n in sorted(os.listdir("/")) if n not in _SIN_MODELOS), "usr/local"]))
_CASA = re.compile(r"\$HOME\b|\$\{HOME\}")
_ESCAPADO = re.compile(r"\\([ ()&'\[\]{}!$*?#~;<>|])")   # como lo escribe una terminal: `Mis\ modelos\ \(copia\)`
_MAX_VARIABLE = 40
_INICIAL = 6   # letras con las que se descarta que un nombre esté en una carpeta
_ANTES_DE_RELATIVA = re.compile(r"""(?:\A|[^\w./-]|\./|(?:\$\w+|[})])["']?/)\Z""")   # `$BASE/`, `"${BASE}"/`, `$(dirname "$0")/`
_PALABRA = re.compile(r"\w+")
_UNICODE = re.compile(r"(?:\\u[0-9a-fA-F]{4})+")
_ACABA = frozenset(" \t\"'`,;:)]}>|&<=*#?\\")   # donde puede acabar una ruta escrita sin comillas
_COMODIN = frozenset("*?[{$% \t\"'")               # tras la barra: se nombra la carpeta (`/m/*.gguf`)
_SOLO_REPO = re.compile(r"(?:hf:)?([\w][\w.-]*/[\w][\w.-]*)(?:[:@].*)?\Z", re.S)   # `org/modelo:Q4_K_S`, `hf:org/modelo@revisión`
_NOMBRE_REPO = re.compile(r"(?<![\w./-])([\w][\w.-]*/[\w][\w.-]*)")
_REVISION = re.compile(r"(?<![0-9a-f])[0-9a-f]{40}(?![0-9a-f])")
_PESOS = (".gguf", ".safetensors", ".bin", ".npz", ".pt", ".pth", ".ckpt", ".onnx", ".pte")
_TROZO = re.compile(r"(.+)-(\d+)-of-(\d+)(\.\w+)\Z", re.S)
_INDICE = ".index.json"   # nombra los trozos de un modelo sin ruta
_AUXILIAR = re.compile(r"mmproj|vision|draft|borrador|mtp|dflash|eagle|ngram|tabla|adapt(?:er|ador)|(?<![a-z])lora", re.I)   # lo que un motor abre junto a otro
_CONFIGURACIONES = (".json", ".toml", ".yaml", ".yml", ".ini", ".conf", ".cfg", ".env", ".plist",
                    ".sh", ".zsh", ".bash", ".command", ".py")
_FICHA_DE_ADAPTADOR = "adapter_config.json"
_RUTAS_DEL_MODELO = ("pesos", "ruta", "modelo_dir")
_PROCEDENCIA = ("notas", "origen", "origen_descarga")   # de dónde vino un modelo, también la revisión que ya sustituyó: no es usarla
SERVICIOS_DEL_MAC = ("/Library/LaunchAgents", "/Library/LaunchDaemons")
DOCUMENTOS = (".md", ".mdx", ".txt", ".rst", ".html")   # explican; no arrancan nada
SPLASH = os.path.join(rutas.H, "Library", "Application Support", "Splash", "models")


@dataclass(frozen=True)
class Uso:
    quien: str                   # un modelo, una carpeta o un archivo de configuración
    modelo: str | None = None    # el id del catálogo, si es un modelo
    carpeta: str | None = None   # la que une varios enlaces, o el enlace si lleva a una carpeta entera
    propio: bool = False         # lo apunta el estado de Brida, no otro programa
    proceso: bool = False        # un programa en marcha


def _corto(ruta: str) -> str:
    return "~" + ruta[len(rutas.H):] if ruta.startswith(rutas.H + os.sep) else ruta


def _legible(texto: str) -> str:
    """El texto con las rutas como están en el disco: sin las formas de escribirlas en JSON, en un guion o en una dirección."""
    texto = _ESCAPADO.sub(r"\1", _UNICODE.sub(lambda m: json.loads(f'"{m[0]}"'), texto.replace("\\/", "/")))
    if "file://" in texto and "%" in texto:
        texto += "\n" + unquote(texto)
    return _CASA.sub(lambda _: os.path.expanduser("~"), texto).replace("/System/Volumes/Data/", "/")


def _textos_de(valor, sin: tuple[str, ...] = ("notas",)) -> Iterator[str]:
    """Los textos de una configuración, menos las notas: ahí una persona cuenta cosas, y nombrar una carpeta no es usarla.
    Una clave también puede ser una ruta."""
    if isinstance(valor, dict):
        for clave, sub in valor.items():
            if clave not in sin:
                yield from [clave] if "/" in clave else ()
                yield from _textos_de(sub, sin)
    elif isinstance(valor, list):
        for sub in valor:
            yield from _textos_de(sub, sin)
    elif isinstance(valor, str):
        yield valor


def descifrar(crudo: bytes) -> str | None:
    """El texto de una configuración, también en UTF-16 o en plist binario, o None si es otra cosa."""
    if crudo.startswith(b"bplist"):
        try:
            return "\n".join(_textos_de(plistlib.loads(crudo)))
        except (ValueError, plistlib.InvalidFileException, OverflowError):
            return None
    if crudo.startswith((codecs.BOM_UTF16_LE, codecs.BOM_UTF16_BE)):
        return crudo.decode("utf-16", "replace")
    return None if b"\0" in crudo[:4096] else crudo.decode("utf-8", "replace")


def nombra_alguna(archivo, carpetas: Iterable[str]) -> bool:
    """Si un archivo abierto, demasiado grande para analizarlo, nombra alguna de esas carpetas."""
    with mmap.mmap(archivo.fileno(), 0, access=mmap.ACCESS_READ) as datos:
        return any(datos.find(os.fsencode(c)) >= 0 for c in carpetas)


def _menciones(texto: str, nombre: str) -> Iterator[int]:
    """Dónde empieza una ruta relativa por ese nombre: suelto, tras `./` o tras una variable o una orden. Dentro de otra ruta es otra cosa."""
    i = texto.find(nombre)
    while i >= 0:
        antes, despues = texto[max(0, i - _MAX_VARIABLE):i], texto[i + len(nombre):i + len(nombre) + 1]
        if not (despues.isalnum() or despues in ("_", "-")) and _ANTES_DE_RELATIVA.search(antes):
            yield i
        i = texto.find(nombre, i + 1)


def _trozos(ruta: str) -> list[str]:
    """Un peso repartido se nombra por uno de sus trozos: los demás se abren con él."""
    m = _TROZO.match(os.path.basename(ruta))
    if not m or int(m[3]) > 9999:
        return [ruta]
    return [os.path.join(os.path.dirname(ruta), f"{m[1]}-{i:0{len(m[2])}d}-of-{m[3]}{m[4]}") for i in range(int(m[3]) + 1)]


class Usos:
    """Lo que usa cada cual, tal como estaba al leerlo. Cada carpeta se lista una vez: a la misma se llega desde muchos sitios. Para
    mirar otra vez hace falta otro."""

    def __init__(self, hubs: Iterable[str] | None = None, mirando: list[str] | None = None) -> None:
        self._listadas: dict[str, list[os.DirEntry] | PermissionError] = {}
        self._mirando = mirando or [""]   # la carpeta que se está abriendo: si no contesta, es la que hay que nombrar
        self._hubs = [os.path.realpath(h) for h in hubs or bibliotecas.hubs()]
        self._archivos: dict[Inodo, set[Uso]] = defaultdict(set)
        self._pasos: dict[Inodo, set[Uso]] = defaultdict(set)     # cada sitio por el que se pasa y las carpetas que lo contienen
        self._enteras: dict[Inodo, set[Uso]] = defaultdict(set)   # las carpetas que se usan con todo lo que tengan
        self._de_carpeta: dict[str, set[Inodo]] = defaultdict(set)
        self._vistas: set[tuple] = set()
        self._existen: dict[str, bool] = {}
        self._reales: dict[str, str] = {}
        self._saltos: dict[str, str | None] = {}
        self._finales: dict[str, os.stat_result | None] = {}
        self._montadas: dict[str, bool] = {}
        self._empiezan: dict[str, dict[str, int] | None] = {}
        self._son_carpeta: dict[str, bool] = {}
        self._inodos: dict[str, Inodo | None] = {}
        self._nombradas: set[Inodo | None] = set()   # lo que el catálogo dice de cada modelo con su ruta
        self._generales = _carpetas_generales(self._hubs)
        casa = os.path.realpath(rutas.H)
        self._personales = {os.path.join(casa, n) for n in _PERSONALES}   # sin nombrarlas enteras no se mira dentro
        self._grandes: dict[str, bool] = {}
        self._nombres: dict[str, list[tuple[str, str]]] = {}
        self._propias = _propias()
        self._repos: dict[str, list[str]] = defaultdict(list)        # `org/modelo` → sus carpetas
        self._revisiones: dict[str, list[str]] = defaultdict(list)
        for hub in self._hubs:
            for repo in self._entradas(hub):
                if cache_hf.es_repo(repo.name):
                    self._repos[repo.name.split("--", 1)[1].replace("--", "/").casefold()].append(repo.path)
                    for revision in self._entradas(os.path.join(repo.path, "snapshots")):
                        self._revisiones[revision.name].append(revision.path)

    # ── Lectura ──
    def _entradas(self, carpeta: str, *, exigir: bool = False, responde: bool = False) -> list[os.DirEntry]:
        """`_entradas`, con memoria. Un permiso que falta se recuerda y solo importa a quien lo exige."""
        if carpeta not in self._listadas:
            self._mirando[0] = carpeta
            try:
                self._listadas[carpeta] = _entradas(carpeta, exigir=True, responde=responde)
            except PermissionError as e:
                self._listadas[carpeta] = e
        entradas = self._listadas[carpeta]
        if isinstance(entradas, PermissionError):
            if exigir:
                raise entradas
            return []
        return entradas

    def _de_un_modelo(self, carpeta: str) -> list[os.DirEntry]:
        """Lo que hay en la carpeta que alguien nombra. Una que no se puede listar se salta, salvo que sea la de un modelo: no se
        sabría qué pesos enlaza, y pasarían por no usarlos nadie."""
        es_modelo = any(os.path.lexists(os.path.join(carpeta, nombre)) for nombre in _DE_MODELO)
        return self._entradas(carpeta, exigir=es_modelo)

    def _en_cache(self, ruta: str) -> bool:
        return any(ruta.casefold().startswith(h.casefold() + os.sep) for h in self._hubs)

    def _general(self, carpeta: str) -> bool:
        """Una carpeta con modelos de todos: la casa, un disco, una caché o una biblioteca. Nombrarla no es usar cada uno."""
        if carpeta not in self._montadas:
            self._montadas[carpeta] = os.path.ismount(carpeta)
        return carpeta.count(os.sep) < 2 or self._montadas[carpeta] or any(d == carpeta or d.startswith(carpeta.rstrip(os.sep) + os.sep) for d in self._generales)

    def _inodo(self, ruta: str) -> Inodo | None:
        if ruta not in self._inodos:
            try:
                info = os.lstat(ruta)
                self._inodos[ruta] = (info.st_dev, info.st_ino)
            except (FileNotFoundError, NotADirectoryError):
                self._inodos[ruta] = None
        return self._inodos[ruta]

    def _lexica(self, ruta: str) -> str:
        """`cache_hf._lexica`, sin resolver otra vez la misma carpeta."""
        carpeta, nombre = os.path.split(os.path.abspath(ruta))
        if carpeta not in self._reales:
            self._reales[carpeta] = os.path.realpath(carpeta)
        return os.path.join(self._reales[carpeta], nombre)

    def _paso(self, ruta: str, uso: Uso) -> None:
        while len(ruta) > 1 and ("paso", ruta, uso) not in self._vistas:
            self._vistas.add(("paso", ruta, uso))
            if inodo := self._inodo(ruta):
                self._pasos[inodo].add(uso)
            ruta = os.path.dirname(ruta)

    def anotar(self, ruta: str, uso: Uso, *, entera: bool = False, con_vecinos: bool = True) -> None:
        """Cuenta como usado lo que se abre por `ruta`. `entera`: si es una carpeta, se sigue todo lo que tiene, a cualquier
        profundidad."""
        if not self._existe(ruta):
            return
        actual = self._lexica(ruta)
        if (actual, uso, entera, con_vecinos) in self._vistas:
            return
        self._vistas.add((actual, uso, entera, con_vecinos))
        for _ in range(_MAX_SALTOS):
            self._paso(actual, uso)
            if con_vecinos and actual.lower().endswith((*_PESOS, _INDICE)):
                self._vecinos(actual, uso)
            siguiente = self._salto(actual)
            if siguiente is None:
                break
            if not siguiente:
                return   # un enlace roto no usa nada
            actual = siguiente
        if actual not in self._finales:
            try:
                self._finales[actual] = os.stat(actual)
            except FileNotFoundError:
                self._finales[actual] = None
        info = self._finales[actual]
        if info is None:
            return
        if stat.S_ISREG(info.st_mode):
            self._archivo(info, uso)
        elif stat.S_ISDIR(info.st_mode):
            self._carpeta(actual, uso, entera)

    def _salto(self, ruta: str) -> str | None:
        """Adónde lleva un enlace: None si no lo es y vacío si está roto. Al mismo se llega desde muchas configuraciones."""
        if ruta not in self._saltos:
            siguiente = None
            if os.path.islink(ruta):
                destino = os.path.join(os.path.dirname(ruta), os.readlink(ruta))
                siguiente = self._lexica(destino) if self._existe(destino) else ""
            self._saltos[ruta] = siguiente
        return self._saltos[ruta]

    def _existe(self, ruta: str) -> bool:
        """Con memoria por carpeta: una configuración nombra miles de rutas y casi ninguna está. Un disco que no responde no se
        toca: lanza `OSError`."""
        ruta = os.path.normpath(ruta)
        if not self._es_carpeta(os.path.dirname(ruta)):
            return False
        if ruta not in self._existen:
            self._existen[ruta] = os.path.lexists(ruta)
        return self._existen[ruta]

    def _es_carpeta(self, carpeta: str) -> bool:
        if carpeta not in self._son_carpeta:
            madre = os.path.dirname(carpeta)
            sondeada = self._son_carpeta.get(madre) and not os.path.ismount(carpeta) and not os.path.islink(carpeta)
            if not sondeada and rutas.inaccesible(carpeta):
                raise OSError(f"{carpeta} no responde")
            self._son_carpeta[carpeta] = os.path.isdir(carpeta)
        return self._son_carpeta[carpeta]

    def _archivo(self, info: os.stat_result, uso: Uso) -> None:
        inodo = (info.st_dev, info.st_ino)
        self._archivos[inodo].add(uso)
        if uso.carpeta and os.path.isdir(uso.carpeta) and not os.path.islink(uso.carpeta):
            self._de_carpeta[uso.carpeta].add(inodo)

    def _carpeta(self, carpeta: str, uso: Uso, entera: bool) -> None:
        if self._general(carpeta) or not (inodo := self._inodo(carpeta)):
            return
        enlazada = bool(uso.carpeta) and os.path.islink(uso.carpeta)
        if enlazada:
            self._de_carpeta[uso.carpeta].add(inodo)
        if entera or enlazada or self._en_cache(carpeta) or _es_de_modelo(self._de_un_modelo(carpeta)):
            self._enteras[inodo].add(uso)
        if entera or self._en_cache(carpeta):
            if not permiso_macos.deja_abrir(carpeta):
                raise _sin_permiso(carpeta)
            for archivo in cache_hf._archivos(carpeta):
                self.anotar(archivo, uso, entera=entera, con_vecinos=False)
        else:
            self._enlaces_de(carpeta, uso)

    def _enlaces_de(self, carpeta: str, uso: Uso, nivel: int | None = None, modelo: str | None = None) -> None:
        """Lo que enlaza una carpeta. Se baja a las que tiene dentro si es de un modelo: otra puede ser un proyecto entero."""
        entradas = self._entradas(carpeta)
        if nivel is None:
            nivel = _HONDO if _es_de_modelo(entradas) else 0
        modelo = modelo or carpeta
        for entrada in entradas:
            if uso.modelo and self._inodo(entrada.path) in self._nombradas:
                continue   # es de otro modelo del catálogo que comparte la carpeta, o ya consta
            if entrada.is_symlink() or uso.modelo and entrada.name.lower().endswith(_PESOS) and _AUXILIAR.search(entrada.path, len(modelo)):
                self.anotar(entrada.path, uso, con_vecinos=False)
            elif nivel and self._se_baja(entrada):
                self._enlaces_de(entrada.path, uso, nivel - 1, modelo)

    def _se_baja(self, entrada: os.DirEntry) -> bool:
        return entrada.is_dir(follow_symlinks=False) and entrada.name not in _NO_SE_BAJA and entrada.path not in self._hubs

    def _vecinos(self, ruta: str, uso: Uso) -> None:
        """Lo que un motor abre con ese archivo sin que nadie lo nombre: sus demás trozos y, fuera de la caché, lo que hay en su
        carpeta. Las de al lado son montajes de otras versiones del mismo modelo, o de otros."""
        for trozo in _trozos(ruta):
            if trozo != ruta:
                self.anotar(trozo, uso, con_vecinos=False)
        carpeta = os.path.dirname(ruta)
        if self._en_cache(ruta) or ("vecinos", carpeta, uso) in self._vistas:
            return
        self._vistas.add(("vecinos", carpeta, uso))
        general = self._general(carpeta)
        if any(e.name in _DE_MODELO for e in self._entradas(carpeta, exigir=not general)) and not general:   # tiene pesos: importa
            self._enteras[self._inodo(carpeta)].add(uso)   # el modelo es la carpeta
        self._enlaces_de(carpeta, uso, 0 if general else None)
        if general:
            return
        if not self._general(os.path.dirname(carpeta)):
            for vecina in self._entradas(os.path.dirname(carpeta)):
                if vecina.path != carpeta and self._se_baja(vecina):
                    self._enlaces_de(vecina.path, Uso(_corto(vecina.path), carpeta=vecina.path))

    # ── Lo que nombra un texto ──
    def _rutas_en(self, texto: str) -> Iterator[str]:
        """Las rutas de un texto ya legible que existen. Una ruta puede llevar espacios, comas o apóstrofos: dónde acaba lo dice el disco."""
        for linea in texto.splitlines():
            for inicio in _INICIO.finditer(linea):
                yield from self._rutas_desde(os.path.expanduser(linea[inicio.start():inicio.start() + _MAX_RUTA]))

    def _rutas_desde(self, resto: str) -> Iterator[str]:
        carpeta = ""
        while (barra := resto.find("/", len(carpeta) + 1)) > 0 and self._es_carpeta(resto[:barra]):
            carpeta = resto[:barra]
        tramo = resto[len(carpeta) + 1:barra if barra > 0 else None]
        if carpeta and (not tramo or tramo[0] in _COMODIN):
            yield carpeta
        for i in range(1, self._hasta(carpeta, tramo) + 1 if tramo else 0):
            if i == len(tramo) or tramo[i] in _ACABA or tramo[i] == "." and tramo[i + 1:i + 2] in ("", " "):
                if self._existe(ruta := f"{carpeta}/{tramo[:i]}"):
                    yield ruta

    def _hasta(self, carpeta: str, tramo: str) -> int:
        """Cuánto puede ocupar en `tramo` el nombre de algo de la carpeta: casi siempre nada, y así no se pregunta al disco por cada
        sitio donde podría acabar. En un disco aparte no se mira: listarlo pediría permiso, y preguntar por un nombre no."""
        if carpeta not in self._empiezan:
            entradas = None
            if carpeta and not f"{carpeta}/".startswith("/Volumes/"):
                with contextlib.suppress(OSError):
                    entradas = self._entradas(carpeta, exigir=True)
            largos: dict[str, int] | None = None if entradas is None else {}
            for nombre in (_doblada(e.name) for e in entradas or ()):
                largos[nombre[:_INICIAL]] = max(len(nombre), largos.get(nombre[:_INICIAL], 0))
            self._empiezan[carpeta] = largos
        largos = self._empiezan[carpeta]
        if largos is None:
            return len(tramo)
        inicial = _doblada(tramo[:_INICIAL])
        propias = len("..") if tramo.startswith(".") else 0   # `modelos/.` y `modelos/..` no salen en ninguna lista
        return min(len(tramo), max(propias, *(largos.get(inicial[:n], 0) for n in range(1, _INICIAL + 1))))

    def _relativas(self, texto: str, bases: Iterable[str]) -> Iterator[str]:
        """Los pesos y las configuraciones que un texto nombra desde alguna de esas carpetas: `modelos/m.gguf`, `../m.gguf` o
        `$BASE/m.gguf`. Se busca lo que hay en cada una, que es poco, y no todo lo que en el texto parezca una ruta."""
        bases = {os.path.normpath(b) for b in bases}
        if "../" in texto:
            bases |= {os.path.dirname(b) for b in bases}
        nombres = {base: suyos for base in bases - self._personales if (suyos := self._modelos_en(base))}
        if not nombres:
            return
        texto = unicodedata.normalize("NFC", texto)
        palabras = set(_PALABRA.findall(texto))   # se recorre el texto una vez, no una por cada nombre
        for base, suyos in nombres.items():
            for nombre in (n for n, primera in suyos if primera in palabras):
                for i in _menciones(texto, nombre):
                    linea = texto[i:i + _MAX_RUTA].partition("\n")[0]
                    yield from (r for r in self._rutas_desde(f"{base}/{linea}")
                                if r.lower().endswith((*_PESOS, *_CONFIGURACIONES)) or self._es_carpeta(r) and _es_de_modelo(self._entradas(r)))

    def _modelos_en(self, base: str) -> list[tuple[str, str]]:
        """Los nombres de una carpeta que pueden llevar a unos pesos, cada uno con su primera palabra: los de sus carpetas, sus
        enlaces y sus pesos."""
        if base not in self._nombres:
            nombres = [unicodedata.normalize("NFC", e.name) for e in self._entradas(base)
                       if (e.is_symlink() or e.is_dir(follow_symlinks=False) or e.name.lower().endswith(_PESOS))
                       and e.path not in self._personales and e.name not in _NO_SE_BAJA]
            self._nombres[base] = [(n, m[0]) for n in nombres if (m := _PALABRA.search(n))]
        return self._nombres[base]

    def _leer_texto(self, texto: str, uso: Uso, *, seguir: int = 0, por_nombre: bool = False,
                    desde: Iterable[str] | None = ()) -> None:
        """Lo que nombra un texto. `seguir`: cuántas veces se abre la configuración o el guion que nombre. `por_nombre`: también
        los repositorios que carga por su nombre, sin decir la revisión. `desde`: las carpetas de las que parten sus rutas
        relativas, además de las que él mismo nombra; None si no las tiene."""
        texto = _legible(texto)
        rutas_ = set(self._rutas_en(texto))
        if desde is not None and not uso.propio:
            rutas_ |= set(self._relativas(texto, [*desde, *filter(self._es_carpeta, rutas_)]))
        for ruta in rutas_:
            self.anotar(ruta, uso)
            self._leer_guion(ruta, uso, seguir, por_nombre, desde or ())
        if por_nombre:
            for nombre in {n.rstrip(".").casefold() for n in _NOMBRE_REPO.findall(texto)}:
                for repo in self._repos.get(nombre, ()):
                    self.anotar(repo, uso)
        if not uso.propio and not uso.modelo:
            for revision in set(_REVISION.findall(texto)):
                for carpeta in self._revisiones.get(revision, ()):
                    self.anotar(carpeta, uso)

    def _leer_guion(self, nombrada: str, uso: Uso, seguir: int, por_nombre: bool = False, desde: Iterable[str] = ()) -> None:
        """Una receta o un guion también nombran pesos. Los archivos de Brida, no: hablan de todos los modelos."""
        self._leer_adaptador(nombrada, uso)
        ruta = os.path.realpath(nombrada)
        if not seguir or ("guion", ruta, uso) in self._vistas or "/gestor_modelos/" in ruta or any(ruta == p or ruta.startswith(p + os.sep) for p in self._propias):
            return
        self._vistas.add(("guion", ruta, uso))
        # En la caché el nombre está en el enlace: el archivo se llama como su huella.
        declarada = nombrada.lower().endswith(_CONFIGURACIONES) or ruta.lower().endswith(_CONFIGURACIONES)
        if declarada or not os.path.splitext(ruta)[1]:
            self._leer_texto(self._leer(ruta, declarada), uso, seguir=seguir - 1, por_nombre=por_nombre,
                             desde=[*desde, os.path.dirname(os.path.abspath(nombrada)), os.path.dirname(ruta)])

    def _leer_adaptador(self, ruta: str, uso: Uso) -> None:
        """Un adaptador se abre con el modelo sobre el que se entrenó, que solo nombra su propia ficha."""
        carpeta = ruta if self._es_carpeta(ruta) else os.path.dirname(ruta) if ruta.lower().endswith(_PESOS) else None
        ficha = carpeta and os.path.join(carpeta, _FICHA_DE_ADAPTADOR)
        if not ficha or ("adaptador", ficha, uso) in self._vistas or not self._existe(ficha):
            return
        self._vistas.add(("adaptador", ficha, uso))
        texto = self._leer(ficha, True)
        self._leer_texto(texto, uso, desde=[carpeta])
        with contextlib.suppress(ValueError):
            self._cargados_por_nombre(json.loads(texto), uso)

    def _cargados_por_nombre(self, spec, uso: Uso, heredado: dict | None = None) -> None:
        """Los repositorios que se cargan por su nombre: la revisión fijada o, sin ella, la que hoy es la principal. Si además hay
        una ruta, es ella la que se abre y el nombre solo dice de qué modelo se trata."""
        if isinstance(spec, list):
            for x in spec:
                self._cargados_por_nombre(x, uso, heredado)
        if not isinstance(spec, dict):
            return
        datos = {**(heredado or {}), **{k: v for k, v in spec.items() if k not in _PROCEDENCIA}}
        directos = {k: [x for x in (v if isinstance(v, list) else [v]) if isinstance(x, str)] for k, v in datos.items()}
        # Una ruta ya dice qué archivo abre: la revisión que lleva dentro no es otra que se use entera.
        textos = [t for suyos in directos.values() for t in suyos if not t.startswith(("/", "~"))]
        repos = {c for t in textos if (m := _SOLO_REPO.match(t)) for c in self._repos.get(m[1].casefold(), ())}
        fijadas = {c for t in textos for r in _REVISION.findall(t) for c in self._revisiones.get(r, ())}
        for carpeta in fijadas:
            if not repos or os.path.dirname(os.path.dirname(carpeta)) in repos:
                self.anotar(carpeta, uso)
        if not spec.get("motores") and not any(directos.get(k) for k in _RUTAS_DEL_MODELO):
            for repo in repos - {os.path.dirname(os.path.dirname(c)) for c in fijadas}:
                self.anotar(self._principal(repo), uso)
        simples = {k: v for k, v in datos.items() if not isinstance(v, (dict, list))}
        for clave, sub in spec.items():
            if clave not in _PROCEDENCIA:
                for x in sub.values() if clave == "motores" and isinstance(sub, dict) else [sub]:
                    self._cargados_por_nombre(x, uso, simples if clave == "motores" else None)

    def _principal(self, repo: str) -> str:
        """La revisión que se abre al pedir un repositorio sin decir cuál, o todo él si no consta."""
        revision = self._leer(os.path.join(repo, "refs", "main"), True).strip()
        carpeta = os.path.join(repo, "snapshots", revision)
        return carpeta if revision and self._existe(carpeta) else repo

    def _leer(self, ruta: str, declarada: bool) -> str:
        """El contenido de una configuración o un guion; vacío si es un programa u otra cosa. `declarada`: su nombre dice que es
        una configuración."""
        try:
            with _abrir(ruta) as f:
                if os.fstat(f.fileno()).st_size > _MAX_CONFIGURACION:
                    if declarada and ruta not in self._grandes:   # lo nombran varios servicios, y recorrerlo es lo que más tarda
                        self._grandes[ruta] = nombra_alguna(f, self._hubs)
                    if declarada and self._grandes[ruta]:   # un vocabulario no se analiza; si nombra una caché, no se sabe qué usa
                        raise OSError(errno.EFBIG, f"{ruta}: {os.strerror(errno.EFBIG)}")
                    return ""
                crudo = f.read()
        except (FileNotFoundError, _NoEsArchivo):
            return ""
        except PermissionError:
            if os.stat(ruta).st_uid == os.getuid():
                raise
            return ""   # la configuración de un servicio del sistema: no usa los modelos de la persona
        return "" if not declarada and not crudo.startswith((b"#!", b"bplist")) else descifrar(crudo) or ""

    def leer_catalogos(self, catalogos: Iterable[str]) -> None:
        entradas = [entrada for catalogo in catalogos for entrada in _modelos_de(catalogo)]
        for _, spec in entradas:
            for ruta in (r for texto in _textos_de(spec) for r in self._literal(texto)):
                self._nombradas |= {self._inodo(cache_hf._lexica(trozo)) for trozo in _trozos(ruta)}
        self._nombradas.discard(None)
        for ident, spec in entradas:
            uso = Uso(str(spec.get("nombre") or ident) if isinstance(spec, dict) else ident, modelo=ident)
            for texto in _textos_de(spec):
                for ruta in {*self._literal(texto), *self._rutas_en(_legible(texto))}:
                    self.anotar(ruta, uso, entera=True)
                    self._leer_guion(ruta, uso, 2)
            self._cargados_por_nombre(spec, uso)

    def _literal(self, texto: str, desde: str | None = None) -> list[str]:
        """La ruta que es ese valor entero, también si es relativa a la carpeta de trabajo de quien la usa."""
        valores = [os.path.expanduser(texto)] if texto.startswith(("/", "~/")) else [
            os.path.join(desde, v) for v in {texto, texto.partition("=")[2]} if desde and v] if len(texto) < _MAX_RUTA else []
        return [v for v in valores if "\0" not in v and self._existe(v)]

    def leer_textos(self, textos: Iterable[tuple[str, str]]) -> None:
        """(archivo, contenido) de la configuración de otros programas, y de la que Brida guarda de sí misma."""
        propias = tuple(os.path.dirname(f) + os.sep for f in (rutas.SERVICIOS, rutas.OVERRIDES))
        for archivo, texto in textos:
            uso = Uso(_corto(archivo), propio=archivo.startswith(propias))
            # Un listado enorme cita modelos y revisiones de todo el mundo: solo cuentan sus rutas.
            if len(texto) > _MAX_CONFIGURACION:
                for ruta in set(self._rutas_en(_legible(texto))):
                    self.anotar(ruta, uso)
            else:
                self._leer_texto(texto, uso, desde=None if archivo.lower().endswith(DOCUMENTOS) else {
                    os.path.dirname(archivo), os.path.dirname(os.path.realpath(archivo))})

    def leer_servicios(self, carpeta: str) -> None:
        for entrada in self._entradas(carpeta, exigir=carpeta not in SERVICIOS_DEL_MAC):
            if entrada.name.endswith(".plist"):
                try:
                    with _abrir(entrada.path) as f:
                        datos = plistlib.load(f)
                except (FileNotFoundError, _NoEsArchivo):
                    continue
                except PermissionError:
                    if carpeta in SERVICIOS_DEL_MAC:   # de otra cuenta y cerrado: no se puede leer nunca, y no por eso sobra menos
                        continue
                    raise
                except (ValueError, plistlib.InvalidFileException, OverflowError):   # launchd tampoco lo carga
                    continue
                uso, valores = Uso(_corto(entrada.path)), list(_textos_de(datos))
                trabajo = datos.get("WorkingDirectory") if isinstance(datos, dict) else None
                desde = os.path.expanduser(trabajo) if isinstance(trabajo, str) and trabajo.startswith(("/", "~/")) else None
                for ruta in {r for v in valores for r in self._literal(v, desde)}:
                    if ruta != desde:
                        self.anotar(ruta, uso)
                        self._leer_guion(ruta, uso, 2, por_nombre=True, desde=[desde] if desde else [])
                self._leer_texto("\n".join(v for v in valores if v != trabajo), uso, seguir=2, por_nombre=True,
                                 desde=[desde] if desde else [])

    def leer_procesos(self) -> None:
        for orden in set(salida_ps(["ps", "-axww", "-o", "command="], exacta=True).splitlines()):
            if "/" in orden:
                self._leer_texto(orden, Uso(os.path.basename(orden.split(" ")[0]), proceso=True), seguir=1, por_nombre=True)

    def leer_enlaces(self, base: str) -> None:
        """Los enlaces que hay bajo una carpeta, fuera de las cachés, que llevan a algún modelo."""
        pendientes = [raiz := os.path.realpath(base)]
        while pendientes:
            carpeta = pendientes.pop()
            for entrada in self._entradas(carpeta, exigir=True, responde=carpeta != raiz):
                if entrada.is_symlink():
                    # Un enlace a una carpeta es un modelo entero; varios a archivos, las piezas de uno.
                    unidad = entrada.path if entrada.is_dir() else carpeta
                    self.anotar(entrada.path, Uso(_corto(unidad), carpeta=unidad), con_vecinos=False)
                elif self._se_baja(entrada):
                    pendientes.append(entrada.path)

    def leer_caches(self) -> None:
        """Lo que se enlaza desde dentro de una caché sin ser de la forma de siempre: un montaje, o un archivo de otro repositorio."""
        for hub in self._hubs:
            for entrada in self._entradas(hub, exigir=True):
                if not entrada.is_dir(follow_symlinks=False) or entrada.name in ("blobs", ".locks"):
                    continue
                if not cache_hf.es_repo(entrada.name):
                    self.leer_enlaces(entrada.path)
                    continue
                uso = Uso(entrada.name.split("--", 1)[1].replace("--", "/"), carpeta=entrada.path)
                revisiones = os.path.join(entrada.path, "snapshots")
                for enlace in cache_hf._archivos(revisiones) if os.path.isdir(revisiones) else ():
                    if os.path.islink(enlace) and not cache_hf._salto(enlace).startswith(entrada.path + os.sep):
                        self.anotar(enlace, uso, con_vecinos=False)

    # ── Consulta ──
    def _ajenos(self, usos: Iterable[Uso], modelo: str | None, salen: tuple[str, ...] = ()) -> list[Uso]:
        """Los que no son del propio modelo (ni su entrada, ni una carpeta que solo enlaza lo suyo: su montaje, lo que un motor
        preparó para él; ni lo que Brida apuntó) ni se van con él: los enlaces que tiene dentro."""
        usos = [u for u in usos if not (u.carpeta and any(u.carpeta == s or u.carpeta.startswith(s + os.sep) for s in salen))]
        if modelo is None:
            return usos
        suyos = {i for sitios in (self._archivos, self._pasos) for i, quienes in sitios.items()
                 if any(u.modelo == modelo for u in quienes)}
        return [u for u in usos if u.modelo != modelo and not u.propio
                and not (u.carpeta and self._de_carpeta[u.carpeta] <= suyos)]

    def pasa_por(self, ruta: str) -> bool:
        """Si algo de fuera llega a un modelo pasando por esa carpeta o ese archivo."""
        return bool(self._pasos.get(self._inodo(ruta)))

    def modelos_de(self, ruta: str) -> list[str]:
        """Los modelos del catálogo que usan algo de ahí."""
        return sorted({u.modelo for u in self._pasos.get(self._inodo(os.path.realpath(ruta)), ()) if u.modelo})

    def de_otros(self, ruta: str, modelo: str) -> set[str]:
        """Los demás modelos, y las carpetas que montan alguno, que pasan por esa ruta o la usan con toda su carpeta. Una
        configuración que solo la nombra no cuenta: se le enseña a la persona (`quien_la_nombra`). Tampoco la carpeta donde está
        un enlace: al quitarlo solo pierde eso."""
        usos = self._de(ruta)
        suya = os.path.dirname(cache_hf._lexica(ruta))
        return {f"modelo «{u.modelo}»" if u.modelo else u.quien for u in self._ajenos(usos, modelo)
                if u.modelo or u.carpeta and u.carpeta != suya}

    def quien_la_nombra(self, ruta: str, modelo: str, *, procesos: bool = False) -> set[str]:
        """Las configuraciones y los servicios de otros programas que llevan a esa ruta o, con `procesos`, los que están en marcha."""
        return {u.quien for u in self._ajenos(self._de(ruta), modelo) if not u.modelo and not u.carpeta and u.proceso == procesos}

    def _de(self, ruta: str) -> set[Uso]:
        return {u for sitios in (self._pasos, self._archivos) for u in sitios.get(self._inodo(ruta), ())} | self._con_su_carpeta(ruta)

    def _con_su_carpeta(self, ruta: str) -> set[Uso]:
        res: set[Uso] = set()
        while len(ruta := os.path.dirname(ruta)) > 1:
            res |= self._enteras.get(self._inodo(ruta), set())
        return res

    def quien(self, ruta: str, partes: Iterable[str] = (), *, modelo: str | None = None) -> str | None:
        """Quién usa algo de lo que se iría al quitar `ruta` y sus partes. Con `modelo`, quién más que él."""
        partes = tuple(partes)
        formas = {f for c in (ruta, *partes) for f in (cache_hf._lexica(c), os.path.realpath(c) if os.path.isdir(c) else c)}
        dentro = tuple(formas)
        for forma in formas:
            if ajenos := self._ajenos(self._pasos.get(self._inodo(forma), set()) | self._con_su_carpeta(forma), modelo, dentro):
                return _a_quien_nombrar(ajenos)
        salen = lo_que_se_va(ruta, partes)
        veces = defaultdict(int)
        for info in salen.values():
            veces[(info.st_dev, info.st_ino)] += 1
        for inodo in veces:
            if ajenos := self._ajenos(self._archivos.get(inodo, ()), modelo, dentro):
                return _a_quien_nombrar(ajenos)
        if any(info.st_nlink > veces[(info.st_dev, info.st_ino)] for info in salen.values()):
            return idioma.texto("uso_enlace_duro")
        return idioma.texto("comparte_revision") if _enlaza_otra_revision(ruta, partes) else None


def _enlaza_otra_revision(ruta: str, partes: tuple[str, ...]) -> bool:
    """Si una revisión que se queda enlaza un blob de los que se irían: pudo llegar después de decidir qué sobraba."""
    salen = {cache_hf._lexica(c) for c in (ruta, *partes)}
    blobs = {c for c in salen if cache_hf._BLOB.match(c)}
    for repo in {os.path.dirname(os.path.dirname(b)) for b in blobs} - salen:
        for revision in _entradas(os.path.join(repo, "snapshots")):
            if revision.path not in salen and cache_hf.blobs_de(revision.path) & blobs:
                return True
    return False


def _a_quien_nombrar(usos: list[Uso]) -> str:
    """A la persona le dice más el nombre de un modelo que la carpeta de sus enlaces."""
    return min(usos, key=lambda u: (u.modelo is None, u.quien)).quien


def _doblada(nombre: str) -> str:
    """El nombre como lo compara el disco, que no distingue mayúsculas ni cómo se compone una tilde."""
    return unicodedata.normalize("NFD", unicodedata.normalize("NFD", nombre).casefold())


class _NoEsArchivo(OSError):
    pass


def _sin_permiso(ruta: str) -> PermissionError:
    return PermissionError(errno.EPERM, os.strerror(errno.EPERM), ruta)


def _abrir(ruta: str):
    """El archivo, para leerlo. Sin esperar: ni a una tubería en la que nadie escribe, ni a que alguien conteste a macOS."""
    if not permiso_macos.deja_abrir(ruta):
        raise _sin_permiso(ruta)
    try:
        fd = os.open(ruta, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
    except OSError as e:
        if e.errno in (errno.EOPNOTSUPP, errno.ENXIO):   # un socket o un dispositivo: muchos programas llevan uno en su orden
            raise _NoEsArchivo(errno.EINVAL, os.strerror(errno.EINVAL), ruta) from e
        raise
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise _NoEsArchivo(errno.EINVAL, os.strerror(errno.EINVAL), ruta)
    return os.fdopen(fd, "rb")


def _modelos_de(catalogo: str) -> list[tuple[str, object]]:
    try:
        with open(catalogo, encoding="utf-8") as f:
            datos = json.load(f)
    except FileNotFoundError:
        return []
    except ValueError as e:
        raise OSError(f"{catalogo}: {e}") from e
    modelos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
    return list(modelos.items()) if isinstance(modelos, dict) else []


def _es_de_modelo(entradas: list[os.DirEntry]) -> bool:
    return any(e.name.lower().endswith(_PESOS) or e.name in _DE_MODELO for e in entradas)


def _entradas(carpeta: str, *, exigir: bool = False, responde: bool = False) -> list[os.DirEntry]:
    """Lo que hay en una carpeta; vacía si ya no está. Con `exigir`, una que no se puede leer lanza `OSError`: es de las que
    pueden tener enlaces a los modelos. `responde`: se llega desde otra ya leída, sin enlaces, y no hace falta sondear su disco."""
    if not responde and rutas.inaccesible(carpeta):
        raise OSError(f"{carpeta} no responde")
    try:
        if not permiso_macos.deja_abrir(carpeta, sin_enlaces=responde):
            raise _sin_permiso(carpeta)
        with os.scandir(carpeta) as entradas:
            return list(entradas)
    except (FileNotFoundError, NotADirectoryError):
        return []
    except PermissionError:
        if exigir:
            raise
        return []


def _carpetas_generales(hubs: list[str]) -> set[str]:
    casa = os.path.realpath(rutas.H)
    ollama = [os.path.join(b.raiz, "ollama", *resto) for b in bibliotecas.todas() for resto in ((), ("models",), ("models", "blobs"))]
    return {casa, *(os.path.join(casa, n) for n in _PERSONALES), *hubs, *(os.path.join(h, "blobs") for h in hubs),
            *map(os.path.realpath, [*(c for b in bibliotecas.todas() for c in (b.raiz, b.models, b.packs, b.imagen)), *ollama,
                                    *_de_los_motores()])}


def _propias() -> list[str]:
    """Los archivos con los que Brida habla de todos los modelos: que uno los nombre no es usarlos."""
    codigo = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    return [os.path.realpath(r) for r in (codigo, rutas.ESTADO, rutas.CATALOGO, rutas.OVERRIDES, rutas.SERVICIOS, rutas.CATALOGO_IMAGEN)]


def lo_que_se_va(ruta: str, partes: Iterable[str] = ()) -> dict[str, os.stat_result]:
    """{archivo: sus datos} de lo que desaparece al quitar una ruta y sus partes, con lo que se lleva del almacén común."""
    partes = list(partes)
    salen, comunes = {}, set()
    for camino in (ruta, *partes):
        if os.path.islink(camino):
            real = os.path.realpath(camino)
            if cache_hf.es_comun(real) and os.path.lexists(real) and set(cache_hf.usos(real)) <= set(map(cache_hf._lexica, partes)):
                comunes.add(real)
        elif os.path.isdir(camino):
            salen.update((a, os.lstat(a)) for a in cache_hf._archivos(camino) if not os.path.islink(a))
            if cache_hf.es_repo(os.path.basename(camino)):
                comunes |= {c for c in cache_hf.exclusivos(camino) if os.path.lexists(c)}
        elif os.path.lexists(camino):
            salen[camino] = os.lstat(camino)
    return {**salen, **{c: os.lstat(c) for c in comunes}}


def abiertos(rutas_: Iterable[str]) -> set[Inodo]:
    """Los inodos de esos archivos que algún proceso tiene abiertos o en memoria. Lanza `OSError` si no se puede saber."""
    lista, res = sorted(set(rutas_)), set()
    for i in range(0, len(lista), _LSOF_A_LA_VEZ):
        try:
            salida = salida_ps([ruta_lsof(), "-w", "-F", "Di", "--", *lista[i:i + _LSOF_A_LA_VEZ]])
        except subprocess.SubprocessError as e:
            raise OSError(str(e)) from e
        disco = None
        for linea in salida.splitlines():
            if linea.startswith("D"):
                disco = int(linea[1:], 16)
            elif linea.startswith("i") and disco is not None:
                res.add((disco, int(linea[1:])))
            elif linea.startswith("f"):
                disco = None
    return res


def _de_los_motores() -> list[str]:
    from . import alta
    return [rutas.RUNTIMES, alta.ENLACES_MLX, SPLASH, lmstudio.resuelve_modelos()["ruta"], lmstudio.raiz_legada()]


def _carpetas_con_enlaces(hubs: Iterable[str]) -> list[str]:
    """Dónde puede haber enlaces a los modelos: las bibliotecas, lo que rodea a cada caché y las carpetas de los motores."""
    carpetas = [r for b in bibliotecas.todas() for r in (b.raiz, b.imagen)]
    casa = os.path.realpath(rutas.H)
    for hub in hubs:
        alrededor = os.path.dirname(os.path.dirname(hub))
        # `~/.cache` y la casa no son de los modelos: ahí hay de todo.
        if not casa.startswith(alrededor) and os.path.dirname(alrededor) != alrededor and not os.path.ismount(alrededor) \
                and alrededor != os.path.join(casa, ".cache"):
            carpetas.append(alrededor)
    carpetas += _de_los_motores()
    res: list[str] = []
    for carpeta in sorted({os.path.realpath(os.path.expanduser(c)) for c in carpetas}, key=len):
        if not any(carpeta.startswith(otra + os.sep) for otra in res):
            res.append(carpeta)
    return res


def leer(catalogos: Iterable[str] | None = None, textos: Iterable[tuple[str, str]] | None = None,
         hubs: Iterable[str] | None = None, sin_leer: list[str] | None = None) -> Usos:
    """Todo lo que usa archivos de modelos ahora mismo. Lanza `OSError` si algo no se puede leer; `sin_leer` son las
    configuraciones que faltan en `textos`.

    Con plazo: abrir una carpeta puede quedarse esperando a un disco, o a que alguien conteste a un aviso de macOS. Cuenta desde que
    se pasó a la última: muchas carpetas en un disco lento tardan, y no por eso está colgado."""
    mirando, resultado, fallos, hecho = [""], [], [], threading.Event()

    def leer_todo() -> None:
        try:
            resultado.append(_leer_todo(catalogos, textos, hubs, sin_leer, mirando))
        except Exception as e:  # noqa: BLE001 — lo lanza quien espera
            fallos.append(e)
        finally:
            hecho.set()

    threading.Thread(target=leer_todo, name="brida-usos", daemon=True).start()
    actual, desde = mirando[0], time.monotonic()
    while not hecho.wait(_PLAZO_S / 20):
        if mirando[0] != actual:
            actual, desde = mirando[0], time.monotonic()
        elif time.monotonic() - desde >= _PLAZO_S:
            raise OSError(errno.ETIMEDOUT, idioma.texto("uso_sin_respuesta", ruta=_corto(actual)))
    if fallos:
        raise fallos[0]
    return resultado[0]


def _leer_todo(catalogos: Iterable[str] | None, textos: Iterable[tuple[str, str]] | None, hubs: Iterable[str] | None,
               sin_leer: list[str] | None, mirando: list[str]) -> Usos:
    from . import almacenamiento, limpieza
    bibliotecas.exigir_todas()
    usos = Usos(hubs, mirando)
    usos.leer_catalogos(catalogos or (rutas.CATALOGO, rutas.OVERRIDES, rutas.CATALOGO_IMAGEN))
    if textos is None:
        textos = almacenamiento._textos_consumidores(sin_leer := [], grandes=True)
    if sin_leer:
        raise OSError(errno.EACCES, idioma.texto("uso_configuracion_sin_leer", ruta=_corto(sin_leer[0])))
    usos.leer_textos(textos)
    for carpeta in (limpieza.LAUNCH_AGENTS, *SERVICIOS_DEL_MAC):
        usos.leer_servicios(carpeta)
    try:
        usos.leer_procesos()
    except subprocess.SubprocessError as e:
        raise OSError(str(e)) from e
    for carpeta in _carpetas_con_enlaces(usos._hubs):
        usos.leer_enlaces(carpeta)
    usos.leer_caches()
    return usos
