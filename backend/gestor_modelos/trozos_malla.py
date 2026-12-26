"""Los trozos de cada pieza de un GLB de Sculta: una pieza repetida (`union([… for x in …])`) son varios cuerpos separados, y
que la pieza toque algo no quiere decir que lo toquen todos."""
from __future__ import annotations

import json
import struct
from dataclasses import dataclass, field

MAX_TRIANGULOS = 150_000
_INDICE = {5121: ("B", 1), 5123: ("H", 2), 5125: ("I", 4)}

Punto = tuple[float, float, float]
Caja = tuple[Punto, Punto]


@dataclass
class Trozo:
    caja: Caja
    caras: list[tuple[Punto, Punto, Punto]] = field(default_factory=list)


def leer(glb: bytes, piezas: set[str]) -> dict[str, list[Trozo]]:
    """Los trozos de esas piezas, con Z hacia arriba. Falta la pieza que no se sabe leer."""
    res: dict[str, list[Trozo]] = {}
    try:
        n = struct.unpack_from("<I", glb, 12)[0]
        doc, datos = json.loads(glb[20:20 + n]), memoryview(glb)[28 + n:]
        usadas = [nodo["mesh"] for nodo in doc["nodes"] if "mesh" in nodo]
        cuentas = [doc["accessors"][k]["count"] for m in usadas for p in doc["meshes"][m]["primitives"]
                   for k in (p["indices"], p["attributes"]["POSITION"])]
        if any(type(c) is not int or c < 0 for c in cuentas) or sum(cuentas) > MAX_TRIANGULOS * 3:
            return res   # demasiado para mirarlo cara a cara
        for nodo in doc["nodes"]:
            if nodo.get("name") not in piezas or "mesh" not in nodo or {"rotation", "scale", "matrix"} & nodo.keys():
                continue
            hechas = _de_malla(doc, datos, doc["meshes"][nodo["mesh"]])
            if hechas:
                tx, ty, tz = nodo.get("translation") or (0.0, 0.0, 0.0)   # el GLB lleva Y hacia arriba: (x, y, z) es (x, −z, y)
                res[nodo["name"]] = [_trozo([tuple((x + tx, -(z + tz), y + ty) for x, y, z in cara) for cara in caras]) for caras in hechas]
    except (KeyError, IndexError, TypeError, ValueError, struct.error):
        return res
    return res


def _trozo(caras: list) -> Trozo:
    puntos = [p for cara in caras for p in cara]
    return Trozo((tuple(map(min, zip(*puntos))), tuple(map(max, zip(*puntos)))), caras)


def _leer(doc: dict, datos: memoryview, indice: int, letra: str, ancho: int, cuantos: int) -> tuple:
    acceso = doc["accessors"][indice]
    vista = doc["bufferViews"][acceso["bufferView"]]
    if vista.get("byteStride") not in (None, ancho * cuantos):
        raise ValueError("byteStride")
    return struct.unpack_from(f"<{acceso['count'] * cuantos}{letra}", datos, vista.get("byteOffset", 0) + acceso.get("byteOffset", 0))


def _de_malla(doc: dict, datos: memoryview, malla: dict) -> list[list]:
    sitio: dict[tuple, int] = {}   # el GLB repite un vértice por cada cara: aquí es uno por sitio
    padre: list[int] = []
    triangulos: list[tuple[int, int, int]] = []

    def raiz(i: int) -> int:
        while padre[i] != i:
            padre[i] = i = padre[padre[i]]
        return i
    for parte in malla["primitives"]:
        if parte.get("mode", 4) != 4:
            return []
        xyz = _leer(doc, datos, parte["attributes"]["POSITION"], "f", 4, 3)
        propios = []
        for i in range(0, len(xyz), 3):
            p = (round(xyz[i], 5), round(xyz[i + 1], 5), round(xyz[i + 2], 5))
            if p not in sitio:
                sitio[p] = len(padre)
                padre.append(sitio[p])
            propios.append(sitio[p])
        letra, ancho = _INDICE[doc["accessors"][parte["indices"]]["componentType"]]
        caras = _leer(doc, datos, parte["indices"], letra, ancho, 1)
        for a, b, c in zip(caras[::3], caras[1::3], caras[2::3]):
            t = (propios[a], propios[b], propios[c])
            triangulos.append(t)
            padre[raiz(t[1])] = raiz(t[0])
            padre[raiz(t[2])] = raiz(t[0])
    puntos = list(sitio)
    grupos: dict[int, list] = {}
    for a, b, c in triangulos:
        grupos.setdefault(raiz(a), []).append((puntos[a], puntos[b], puntos[c]))
    return [caras for caras in grupos.values() if len(caras) > 3]


# ── ¿Se tocan? ───────────────────────────────────────────────────────────────────────────────────────────────────
def separadas(a: Caja, b: Caja, margen: float) -> bool:
    return any(a[0][e] - b[1][e] > margen or b[0][e] - a[1][e] > margen for e in range(3))


class Contactos:
    """Si dos trozos se tocan de verdad, cara a cara. Con el cálculo gastado, vale con que se toquen sus cajas."""

    def __init__(self, margen: float, presupuesto: int = 1_000_000):
        self.margen, self.quedan = margen, presupuesto

    def tocan(self, a: Trozo, b: Trozo) -> bool:
        if separadas(a.caja, b.caja, self.margen):
            return False
        if not a.caras or not b.caras or self.quedan <= 0:
            return True
        self.quedan -= len(a.caras) + len(b.caras)
        cerca_a = [(c, _caja(c)) for c in a.caras if not separadas(_caja(c), b.caja, self.margen)]
        cerca_b = [(c, _caja(c)) for c in b.caras if not separadas(_caja(c), a.caja, self.margen)]
        for ca, caja_a in cerca_a:
            if self.quedan <= 0:
                return True
            self.quedan -= len(cerca_b)
            for cb, caja_b in cerca_b:
                if separadas(caja_a, caja_b, self.margen):
                    continue
                self.quedan -= 20   # mirar dos caras cuesta unas veinte veces más que descartarlas
                if _caras_juntas(ca, cb, self.margen):
                    return True
        return _dentro(a.caras[0][0], b) or _dentro(b.caras[0][0], a)


def _caja(cara) -> Caja:
    a, b, c = cara
    return tuple(map(min, a, b, c)), tuple(map(max, a, b, c))


def _resta(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def _cruz(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def _por(a, b):
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def _caras_juntas(p, q, margen: float) -> bool:
    return any(_punto_en_cara(v, q, margen) for v in p) or any(_punto_en_cara(v, p, margen) for v in q) \
        or any(_atraviesa(p[i - 1], p[i], q) for i in range(3)) or any(_atraviesa(q[i - 1], q[i], p) for i in range(3))


def _punto_en_cara(v, cara, margen: float) -> bool:
    """¿Está `v` pegado al plano de la cara y, visto desde él, dentro de ella?"""
    a, b, c = cara
    n = _cruz(_resta(b, a), _resta(c, a))
    largo = _por(n, n) ** 0.5
    if largo < 1e-12 or abs(_por(_resta(v, a), n)) > margen * largo:
        return False
    return all(_por(_cruz(_resta(h, d), _resta(v, d)), n) >= -margen * largo * _por(_resta(h, d), _resta(h, d)) ** 0.5
               for d, h in ((a, b), (b, c), (c, a)))


def _atraviesa(d, h, cara) -> bool:
    """¿Cruza la cara el segmento de `d` a `h`?"""
    a, b, c = cara
    e1, e2, r = _resta(b, a), _resta(c, a), _resta(h, d)
    p = _cruz(r, e2)
    det = _por(e1, p)
    if abs(det) < 1e-14:
        return False
    t = _resta(d, a)
    u = _por(t, p) / det
    q = _cruz(t, e1)
    v, w = _por(r, q) / det, _por(e2, q) / det
    return u >= 0 and v >= 0 and u + v <= 1 and 0 <= w <= 1


def _dentro(v, trozo: Trozo) -> bool:
    """¿Está `v` en el interior del trozo? Un rayo hacia fuera cruza un número impar de caras."""
    if any(not trozo.caja[0][e] <= v[e] <= trozo.caja[1][e] for e in range(3)):
        return False
    lejos = tuple(v[e] + d * 2 * (trozo.caja[1][e] - trozo.caja[0][e] + 1) for e, d in enumerate((1.0, 0.317, 0.193)))
    return sum(_atraviesa(v, lejos, c) for c in trozo.caras) % 2 == 1
