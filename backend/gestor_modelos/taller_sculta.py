"""El taller 3D: compila guiones de piezas con Sculta, un programa aparte (GPL-3.0) que Brida descarga de su publicación
oficial y usa por su línea de órdenes.

Corre en el recinto de `aislamiento`: sin red, sin lanzar otros programas y sin ver nada fuera de una subcarpeta del trabajo
que es solo suya. Lo que sale de ahí lo saca Brida, y solo si es un archivo normal: un enlace plantado no lleva a otro sitio.
Lo que sabe del lenguaje lo pregunta al programa instalado (`sculta spec`): Brida no lleva copia de su documentación.
"""
from __future__ import annotations

import contextlib
import json
import math
import os
import re
import shutil
import stat
import struct
import subprocess
import tempfile
import time
from dataclasses import dataclass, field

from . import aislamiento, atado, guion_piezas, procesos, trozos_malla, util
from .trozos_malla import Caja, Contactos, Trozo

PLAZO_S = 60
MEMORIA_GIB = 6.0           # un objeto normal no llega a 1; el guion lo escribe un modelo y puede pedir millones de caras
VIGILA_CADA_S = 0.1
MAX_ARCHIVO = 512 * 1024 ** 2
# Que dos piezas se metan una en otra o que una repetida tenga varios trozos es como se pide construir.
SIN_IMPORTANCIA = ("PART_INTERSECTION", "FLOATING_SHELL", "EMPTY_SCENE")
MAX_APARTADAS, MAX_ARREGLOS, MAX_TROZOS = 150, 60, 1500
TEMAS = ("patterns", "curves")
VISTAS_PX, MINI_PX = 1024, 640
# Lo que se puede exportar. FBX y .blend necesitan un Blender instalado y salir del recinto: no se ofrecen.
FORMATOS = {"glb": "model/gltf-binary", "usdz": "model/vnd.usdz+zip", "obj": "model/obj", "stl": "model/stl",
            "step": "model/step", "3mf": "model/3mf", "ply": "application/x-ply"}


class FalloTaller(RuntimeError):
    """El programa no contestó como se espera: no es un error del guion."""


@dataclass
class Flotante:
    """Unas piezas que se tocan entre ellas pero con nada que llegue al suelo, y cuánto hay que moverlas para que toquen a la
    más cercana de las que sí."""
    piezas: list[str]
    cercana: str
    mover: tuple[float, float, float]
    trozos: tuple[int, int] | None = None     # cuántos flotan y de cuántos, si la pieza no flota entera


@dataclass
class Compilado:
    """Lo que salió de un guion. `guion` es el que compiló; `apartadas`, las sentencias que no, con su error."""
    guion: str
    completo: str
    piezas: dict = field(default_factory=dict)
    apartadas: list[tuple[str, str]] = field(default_factory=list)
    flotan: list[Flotante] = field(default_factory=list)
    avisos: list[str] = field(default_factory=list)

    @property
    def sirve(self) -> bool:
        return bool(self.piezas)

    @property
    def cerradas(self) -> int:
        return sum(1 for p in self.piezas.values()
                   if p.get("watertight") and not p.get("boundary_edges") and not p.get("non_manifold_edges"))

    @property
    def sueltas(self) -> list[str]:
        return [p for f in self.flotan for p in f.piezas]

    @property
    def triangulos(self) -> int:
        return sum(int(p.get("tris") or 0) for p in self.piezas.values())

    @property
    def raices(self) -> list[tuple[str, str]]:
        """Los errores que hay que arreglar: sin los que solo se quejan de que falta una sentencia ya apartada."""
        caidas = {guion_piezas.nombre(s) for s, _ in self.apartadas}
        propios = [(s, e) for s, e in self.apartadas
                   if not ((m := re.search(r"unknown (?:identifier|function) '(\w+)'", e)) and m[1] in caidas - {guion_piezas.nombre(s)})]
        return propios or self.apartadas[:3]


def lanzar_vigilado(orden: list[str], *, cwd: str, env: dict) -> subprocess.CompletedProcess:
    """Lanza el programa y lo corta si tarda o si ocupa demasiada memoria."""
    p = atado.atar(subprocess.Popen(orden, cwd=cwd, env=env, text=True, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE))
    limite, corte = time.monotonic() + PLAZO_S, ""
    while True:
        try:
            salida, errores = p.communicate(timeout=VIGILA_CADA_S)
            return subprocess.CompletedProcess(orden, p.returncode, "" if corte else salida, corte or errores)
        except subprocess.TimeoutExpired:
            if time.monotonic() >= limite:
                corte = f"tarda más de {PLAZO_S} s: usa menos piezas o formas más sencillas"
            elif (procesos.huella_gib(p.pid) or 0) > MEMORIA_GIB:
                corte = f"ocupa más de {MEMORIA_GIB:g} GB: usa menos piezas o formas más sencillas"
            if corte:
                p.kill()


class Taller:
    def __init__(self, binario: str, carpeta: str, *, lanzar=lanzar_vigilado):
        self.binario, self.carpeta, self._lanzar = binario, carpeta, lanzar
        # Nueva cada vez y siempre por su descriptor: el programa puede cambiar por un enlace hasta la propia carpeta.
        self.recinto = tempfile.mkdtemp(prefix="taller-", dir=carpeta)
        self._dir = os.open(self.recinto, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        self._previa = aislamiento.orden(datos=self.recinto, lectura={"MOTOR": os.path.dirname(os.path.realpath(binario))},
                                         subprocesos=False)

    def _correr(self, *argumentos: str) -> subprocess.CompletedProcess:
        return self._lanzar([*self._previa, os.path.realpath(self.binario), *argumentos], cwd=self.recinto,
                            env={"PATH": "/usr/bin:/bin", "HOME": self.recinto, "TMPDIR": self.recinto, "LANG": "en_US.UTF-8"})

    def _meter(self, archivo: str, texto: str) -> None:
        """Un archivo nuevo en el recinto, nunca a través de lo que ya hubiera con ese nombre."""
        try:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(archivo, dir_fd=self._dir)
            with open(os.open(archivo, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=self._dir), "w",
                      encoding="utf-8") as f:
                f.write(texto)
        except OSError:
            raise FalloTaller("no se puede escribir en su carpeta") from None

    def _sacar(self, archivo: str, destino: str | None = None) -> str | None:
        """Lo que dejó el programa, copiado a la carpeta del trabajo; `None` si no lo dejó o no es un archivo normal."""
        try:
            fd = os.open(archivo, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=self._dir)
        except OSError:
            return None
        with open(fd, "rb") as origen:
            datos = os.fstat(origen.fileno())
            if not stat.S_ISREG(datos.st_mode) or datos.st_nlink != 1 or not 0 < datos.st_size <= MAX_ARCHIVO:
                return None
            ruta = os.path.join(self.carpeta, destino or archivo)
            nuevo, temporal = tempfile.mkstemp(dir=os.path.dirname(ruta))
            with open(nuevo, "wb") as f:
                shutil.copyfileobj(origen, f)
        os.replace(temporal, ruta)
        return ruta

    def cerrar(self) -> None:
        os.close(self._dir)
        if os.path.islink(self.recinto):
            os.unlink(self.recinto)
        shutil.rmtree(self.recinto, ignore_errors=True)

    def referencia(self) -> str:
        """El lenguaje, contado por el programa instalado: cambia con cada versión."""
        partes = [self._correr("spec").stdout, *(self._correr("spec", "--topic", t).stdout for t in TEMAS)]
        if not partes[0].strip():
            raise FalloTaller("Sculta no dio la referencia de su lenguaje")
        return "\n".join(p.strip() for p in partes if p.strip())

    def compilar(self, guion: str, nombre: str, *, vistas: bool = True) -> Compilado:
        """Compila el guion y deja `<nombre>.sculta`, `.glb` y, con `vistas`, sus cuatro vistas en `.png`. Una sentencia que
        falla se aparta y se sigue con las demás: casi siempre hay algo que ver y que corregir."""
        ss = guion_piezas.normalizar(guion)
        completo, apartadas, convertidas, arreglos = "\n".join(ss), [], set(), 0
        datos: dict = {}
        while ss and len(apartadas) <= MAX_APARTADAS:
            texto = "\n".join(ss)
            self._meter(f"{nombre}.sculta", texto + "\n")
            r = self._correr("eval", "--scene", "--json", "--no-fs", "--critique", "--profile", "visual", "--out", f"{nombre}.glb",
                             *(("--render", f"{nombre}.png", "--size", str(VISTAS_PX), "--aa") if vistas else ()), f"{nombre}.sculta")
            datos = _json(r.stdout)
            if datos.get("ok"):
                if (n := re.search(r"consumed helper part\(s\) \[([^\]]*)\]", r.stderr)) and n[1] not in convertidas:
                    convertidas.add(n[1])
                    ocultas = guion_piezas.ocultar(ss, {x.strip() for x in n[1].split(",")})
                    if ocultas != ss:
                        ss = ocultas
                        continue
                listas = {m for a in datos.get("warnings") or [] for m in re.findall(r"'(\w+)' holds a list of meshes", str(a))} - convertidas
                if not listas:
                    break
                convertidas |= listas   # una lista de piezas no sale en el resultado: junta, sí
                ss = [f"{n} = union({s.split('=', 1)[1].strip()})" if (n := guion_piezas.nombre(s)) in listas else s for s in ss]
                continue
            entero = str(datos.get("error") or r.stderr or "").strip()
            error = entero[:400] or f"código {r.returncode}"
            if "empty scene" in error:   # solo medidas y funciones, todavía sin piezas
                break
            k = _sentencia_de(ss, error)
            if k is None:   # no es de una sentencia: demasiado pesado, o algo con lo que el programa no puede
                return Compilado("", completo, apartadas=[("(el guion entero)", error)])
            if arreglos < MAX_ARREGLOS and (nueva := _corregida(ss, k, entero)):
                ss[k], arreglos = nueva, arreglos + 1
                continue
            apartadas.append((ss.pop(k), error))
        piezas = (datos.get("parts") or {}) if datos.get("ok") else {}
        with util.abrir_privado(os.path.join(self.carpeta, f"{nombre}.sculta"), "w") as f:
            f.write("\n".join(ss) + "\n")
        if piezas and not (self._sacar(f"{nombre}.glb") and (not vistas or self._sacar(f"{nombre}.png"))):
            raise FalloTaller("compiló, pero no dejó sus archivos")
        lint = datos.get("lint") or {}
        return Compilado("\n".join(ss), completo, piezas, apartadas,
                         flotantes(piezas, lint.get("contacts") or [], self._trozos(nombre, piezas) if vistas else None),
                         [f"{h.get('part')}: {h.get('message')}"[:200] for h in lint.get("findings") or []
                          if h.get("code") not in SIN_IMPORTANCIA])

    def _trozos(self, nombre: str, piezas: dict) -> dict[str, list[Trozo]]:
        if all(int(d.get("components") or 1) == 1 for d in piezas.values()):
            return {}
        with open(os.path.join(self.carpeta, f"{nombre}.glb"), "rb") as f:
            return trozos_malla.leer(f.read(), set(piezas))

    def miniatura(self, nombre: str, piezas: dict, destino: str | None = None) -> str | None:
        """El objeto entero, en perspectiva y desde un poco arriba, para la persona."""
        destino = destino or f"{nombre}-mini.png"
        self._meter("camara.json", json.dumps(camara(piezas)))
        r = self._correr("render", "--scene", "--no-fs", "--camera", "camara.json", "--out", destino, f"{nombre}.sculta")
        return self._sacar(destino) if r.returncode == 0 else None

    def exportar(self, nombre: str, formato: str, destino: str) -> str:
        """El guion `nombre` en ese formato, en `destino` (dentro de la carpeta)."""
        if formato not in FORMATOS:
            raise ValueError(formato)
        with open(os.path.join(self.carpeta, f"{nombre}.sculta"), encoding="utf-8") as f:
            self._meter(f"{nombre}.sculta", f.read())
        medida = ("--unit", "in") if formato == "3mf" else ()
        r = self._correr("eval", "--scene", "--no-fs", *medida, "--out", f"{nombre}.{formato}", f"{nombre}.sculta")
        ruta = self._sacar(f"{nombre}.{formato}", destino) if r.returncode == 0 else None
        if ruta is None:
            raise FalloTaller((r.stderr or f"código {r.returncode}").strip()[-300:])
        if formato == "stl":
            _a_pulgadas(ruta)
        return ruta


def _a_pulgadas(ruta: str) -> None:
    """El objeto se modela en metros, de 1 a 5, y un STL no dice en qué está: los programas de impresión leen milímetros y no se
    vería. En pulgadas mide entre 3 y 13 cm, como en el 3MF."""
    with open(ruta, "rb") as f:
        datos = bytearray(f.read())
    caras = struct.unpack_from("<I", datos, 80)[0] if len(datos) >= 84 else -1
    if len(datos) != 84 + 50 * caras:
        raise FalloTaller(f"STL: {len(datos)} bytes, {caras} caras")
    for i in range(caras):
        sitio = 84 + 50 * i + 12   # detrás de la normal
        struct.pack_into("<9f", datos, sitio, *(x * 25.4 for x in struct.unpack_from("<9f", datos, sitio)))
    with open(ruta, "wb") as f:
        f.write(datos)


def camara(piezas: dict) -> dict:
    """Desde el frente y la derecha, a la distancia justa para que quepa todo."""
    bajo = [min(p["bbox_min"][e] for p in piezas.values()) for e in range(3)]
    alto = [max(p["bbox_max"][e] for p in piezas.values()) for e in range(3)]
    centro = [(a + b) / 2 for a, b in zip(bajo, alto)]
    grados, hacia = 28, (0.52, -0.76, 0.39)
    lejos = max(1e-3, math.dist(bajo, alto) / 2) / math.sin(math.radians(grados / 2))
    return {"eye": [c + lejos * h for c, h in zip(centro, hacia)], "target": centro, "up": [0, 0, 1], "width": MINI_PX, "height": MINI_PX,
            "fov_y_degrees": grados}


def _json(salida: str) -> dict:
    for linea in reversed(salida.strip().splitlines()):
        try:
            d = json.loads(linea)
        except ValueError:
            continue
        if isinstance(d, dict):
            return d
    return {}


def _sentencia_de(ss: list[str], error: str) -> int | None:
    """La sentencia de la que habla el error, por su número de línea."""
    m = re.search(r"\bline (\d+)", error)
    if not m:
        return None
    linea, hasta = int(m[1]), 0
    for i, s in enumerate(ss):
        hasta += s.count("\n") + 1
        if linea <= hasta:
            return i
    return len(ss) - 1


def _corregida(ss: list[str], k: int, error: str) -> str | None:
    """La sentencia con el arreglo que propone el propio programa, que reescribe una línea entera. No vale si el fallo es un
    nombre que no existe: el más parecido no tiene por qué ser el que se quería."""
    m = re.search(r"\bline (\d+)(?s:.*?); fix(?: line \1)?: ([^\n]+?)(?:; (?:next|fix line \d+): .*)?$", error, re.M)
    if not m or "unknown identifier" in error:
        return None
    lineas = ss[k].split("\n")
    i = int(m[1]) - 1 - sum(s.count("\n") + 1 for s in ss[:k])
    if not 0 <= i < len(lineas) or lineas[i].strip() == m[2].strip():
        return None
    lineas[i] = m[2].strip()
    nueva = "\n".join(lineas)
    return nueva if guion_piezas.nombre(nueva) == guion_piezas.nombre(ss[k]) else None


def flotantes(piezas: dict, contactos: list[dict], trozos: dict[str, list[Trozo]] | None = None) -> list[Flotante]:
    """Lo que no llega al suelo por ningún contacto, o se queda por debajo. Una pieza repetida se mira trozo a trozo: que uno toque no sujeta a los demás."""
    vecinas: dict[str, set[str]] = {p: {p} for p in piezas}
    for c in contactos:
        a, b = str(c.get("a")), str(c.get("b"))
        if a in vecinas and b in vecinas and c.get("kind") != "Disjoint":
            vecinas[a].add(b)
            vecinas[b].add(a)
    cuerpos = [(p, t) for p, d in piezas.items() for t in ((trozos or {}).get(p) or [Trozo((tuple(d["bbox_min"]), tuple(d["bbox_max"])))])]
    repetidas = {p for p, ts in (trozos or {}).items() if len(ts) > 1}
    if len(cuerpos) < 2:
        return []
    if len(cuerpos) > MAX_TROZOS:
        return flotantes(piezas, contactos) if trozos else []
    alto = max(t.caja[1][2] for _, t in cuerpos) - min(t.caja[0][2] for _, t in cuerpos)
    contacto = Contactos(0.003 * alto)

    def tocan(a: tuple[str, Trozo], b: tuple[str, Trozo]) -> bool:
        if b[0] not in vecinas[a[0]]:
            return False
        return True if a[0] not in repetidas and b[0] not in repetidas else contacto.tocan(a[1], b[1])

    grupos: list[set[int]] = []      # los cuerpos que se tocan entre ellos
    quedan = set(range(len(cuerpos)))
    while quedan:
        cola = [min(quedan)]
        grupo = set(cola)
        quedan -= grupo
        while cola:
            este = cuerpos[cola.pop()]
            nuevos = {i for i in quedan if tocan(este, cuerpos[i])}
            grupo |= nuevos
            quedan -= nuevos
            cola += nuevos
        grupos.append(grupo)
    # El suelo es donde se apoya la mayoría: lo más bajo puede ser justo una pieza que se ha caído de su sitio.
    pies = [min(cuerpos[i][1].caja[0][2] for i in g) for g in grupos]

    def apoyados(suelo: float) -> list[set[int]]:
        return [g for g, z in zip(grupos, pies) if abs(z - suelo) <= 0.02 * alto]
    suelo = min(pies, key=lambda z: (-sum(map(len, apoyados(z))), z))
    firmes = set().union(*apoyados(suelo))
    sueltos = [i for i in range(len(cuerpos)) if i not in firmes]
    enteras = {cuerpos[i][0] for i in sueltos} - {cuerpos[i][0] for i in firmes}
    res = []

    def anotar(nombres: list[str], indices: list[int], de: tuple[int, int] | None = None) -> None:
        mover, cercana = min(((_hueco(cuerpos[i][1].caja, cuerpos[f][1].caja), cuerpos[f][0]) for i in indices for f in firmes),
                             key=lambda h: (sum(x * x for x in h[0]), h[1]))
        res.append(Flotante(nombres, cercana, mover, de))
    pendientes = [i for i in sueltos if cuerpos[i][0] in enteras]
    while pendientes:
        grupo = {cuerpos[i][0] for g in grupos if pendientes[0] in g for i in g}
        anotar(sorted(grupo), [i for i in pendientes if cuerpos[i][0] in grupo])
        pendientes = [i for i in pendientes if cuerpos[i][0] not in grupo]
    for p in piezas:
        if p not in enteras and (suyos := [i for i in sueltos if cuerpos[i][0] == p]):
            anotar([p], suyos, (len(suyos), sum(1 for q, _ in cuerpos if q == p)))
    return res


def _hueco(suelta: Caja, firme: Caja) -> tuple[float, float, float]:
    """Lo que hay que mover un cuerpo en cada eje para que su caja entre un poco en la de otro; ceros si ya se tocan."""
    res = []
    for eje in range(3):
        arriba, abajo = firme[0][eje] - suelta[1][eje], suelta[0][eje] - firme[1][eje]
        res.append(round(arriba + 0.02, 3) if arriba > 0 else round(-abajo - 0.02, 3) if abajo > 0 else 0.0)
    return tuple(res)


def comprobar(binario: str, carpeta: str) -> str:
    """Lo que Brida espera del programa, probado con uno recién instalado. `FalloTaller` si algo ya no es así."""
    taller = Taller(binario, carpeta)
    try:
        return _comprobar(taller)
    finally:
        taller.cerrar()


def _comprobar(taller: Taller) -> str:
    if not all(orden in taller.referencia() for orden in ("box(", "revolve(", "mat(")):
        raise FalloTaller("la referencia del lenguaje ya no describe las formas básicas")
    c = taller.compilar('def gris(p) = p | mat("gris", color=(0.4, 0.4, 0.4))\nbase = gris(box(2, 2, 0.4, z0=0))\n'
                        "columnas = [gris(cyl(0.1, 1, at=(x, 0, 0.85))) for x in (-0.5, 0.5)]\n"
                        "suelta = gris(sphere(0.2, at=(0, 0, 4)))\nrota = base | bisel(0.1)\n", "prueba")
    if set(c.piezas) != {"base", "columnas", "suelta"} or c.cerradas != 3:
        raise FalloTaller(f"de tres piezas cerradas salieron {c.cerradas} de {len(c.piezas)}")
    if [guion_piezas.nombre(s) for s, _ in c.apartadas] != ["rota"]:
        raise FalloTaller("los errores ya no dicen en qué línea están")
    if c.sueltas != ["suelta"]:
        raise FalloTaller("ya no dice qué piezas se tocan")
    if not taller.miniatura("prueba", c.piezas):
        raise FalloTaller("no dibuja las vistas")
    for formato in FORMATOS.keys() - {"usdz"}:   # ese lo escribe Brida desde el GLB
        taller.exportar("prueba", formato, f"prueba-exportada.{formato}")
    return f"compila piezas cerradas, las dibuja y las guarda en {', '.join(f.upper() for f in FORMATOS)}"
