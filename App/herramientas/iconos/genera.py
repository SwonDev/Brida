"""Dibuja los cuatro juegos de trazo de Brida desde una sola geometría por icono.

    uv run --with svgpathtools --with shapely python App/herramientas/iconos/genera.py App/Sources/GestorModelos/Resources/Iconos

Escribe `iconos-<juego>.json`: nombre del icono y su SVG.
"""

import json
import random
import sys

from geometria import I
from shapely.geometry import LineString, Polygon
from shapely.ops import unary_union
from svgpathtools import Line, Path, parse_path
from concurrent.futures import ProcessPoolExecutor
from math import atan2, cos, hypot, sin

f = lambda v: f"{v:.2f}".rstrip("0").rstrip(".")


def subs(d):
    return [Path(*[s for s in q if abs(s.end - s.start) > 1e-6]) for q in parse_path(d).continuous_subpaths()]


def puntos(sub, paso=0.35):
    q = []
    for s in sub:
        k = 1 if isinstance(s, Line) else max(6, int(s.length() / paso))
        for i in range(k):
            z = s.point(i / k)
            q.append((z.real, z.imag))
    z = sub[-1].end
    q.append((z.real, z.imag))
    return q


def cerrado(sub):
    return abs(sub[0].start - sub[-1].end) < 1e-6


def area(d):
    return unary_union([Polygon(puntos(s)).buffer(0) for s in subs(d)])


def traza(d, w):
    g = []
    for s in subs(d):
        p = puntos(s)
        l = LineString(p + ([p[1]] if cerrado(s) else []))
        g.append(l.buffer(w / 2, cap_style="round", join_style="round", quad_segs=8))
    return unary_union(g)


def camino(g):
    g = g.simplify(0.012)
    o = ""
    for p in (g.geoms if hasattr(g, "geoms") else [g]):
        if p.is_empty or p.area < 0.02:
            continue
        for a in [p.exterior, *p.interiors]:
            c = list(a.coords)[:-1]
            o += "M" + "L".join(f"{f(x)} {f(y)}" for x, y in c) + "Z"
    return o


SVG = (
    lambda c: f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" fill="none">{c}</svg>'
)


def linea(ic, w=1.5, tono=0):
    o = ""
    for t, d in ic:
        if t in "BLD":
            if t == "B" and tono:
                o += f'<path d="{d}" fill="#000" fill-opacity="{tono}"/>'
            o += f'<path d="{d}" stroke="#000" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"/>'
        else:
            o += f'<path d="{d}" fill="#000" stroke="#000" stroke-width="{.5 if t=="S" else 0}" stroke-linejoin="round"/>'
    return SVG(o)


def solido(ic):
    cu = []
    li = []
    co = []
    cr = [area(d) for t, d in ic if t == "B"]
    dm = [a.distance(b) for i, a in enumerate(cr) for b in cr[i + 1 :] if a.distance(b) > 0.3]
    crece = max(0.15, min([0.8] + [(x - 1.35) / 2 for x in dm]))
    for t, d in ic:
        if t == "B":
            cu.append(area(d).buffer(crece, join_style="round"))
        elif t == "L":
            li.append(traza(d, 2.3))
        elif t == "S":
            li.append(area(d).buffer(0.45, join_style="round"))
        elif t == "D":
            co.append(traza(d, 1.7))
        elif t == "P":
            co.append(area(d).buffer(0.15))
    # dos cuerpos vecinos no se funden: el posterior abre un hueco en los de antes
    base = None
    for c in cu:
        base = (
            c
            if base is None
            else (
                base.difference(c.buffer(1.1)).union(c)
                if base.distance(c) < 1.1 and base.intersection(c).area < c.area * 0.5
                else base.union(c)
            )
        )
    corte = unary_union(co) if co else None
    if base is not None and corte is not None:
        base = base.difference(corte)
    lin = unary_union(li) if li else None
    if base is not None and lin is not None:
        g = base.union(lin)
    else:
        g = base if base is not None else lin
    return SVG(f'<path d="{camino(g)}" fill="#000" fill-rule="evenodd"/>')


def mano(nombre, ic):
    r = random.Random("brida-" + nombre)
    g = []

    def onda():
        a = [(r.uniform(0.22, 0.42), r.uniform(0, 6.28), r.uniform(0.2, 0.4)) for _ in range(2)]
        return lambda s: sum(k * sin(s * w + p) for w, p, k in a)

    def pincelada(p, w=1.7):
        # remuestrea por longitud, desplaza con dos ondas lentas, se pasa un poco en los extremos y varía el grosor
        l = LineString(p)
        L = l.length
        if L < 0.5:
            return
        ex = min(0.7, L * 0.08)
        a, b = p[0], p[-1]
        ab = (p[1][0] - a[0], p[1][1] - a[1])
        cd = (b[0] - p[-2][0], b[1] - p[-2][1])
        u = lambda v: (v[0] / (hypot(*v) or 1), v[1] / (hypot(*v) or 1))
        ab, cd = u(ab), u(cd)
        q = [
            (a[0] - ab[0] * ex * r.uniform(0.2, 1), a[1] - ab[1] * ex * r.uniform(0.2, 1)),
            *p,
            (b[0] + cd[0] * ex * r.uniform(0.2, 1), b[1] + cd[1] * ex * r.uniform(0.2, 1)),
        ]
        l = LineString(q)
        L = l.length
        N = max(4, int(L / 0.45))
        ox, oy, gr = onda(), onda(), onda()
        amp = min(1, L / 9)
        pts = []
        for i in range(N + 1):
            s = L * i / N
            z = l.interpolate(s)
            pts.append(
                (
                    z.x + ox(s) * amp,
                    z.y + oy(s) * amp,
                    w * (1 + 0.42 * gr(s) / 0.35 * 0.5) * (0.74 + 0.26 * min(1, 4 * min(i, N - i) / N)),
                )
            )
        g.extend(LineString([m[:2], k[:2]]).buffer((m[2] + k[2]) / 4, quad_segs=5) for m, k in zip(pts, pts[1:]))

    for t, d in ic:
        for s in subs(d):
            if t in "SP":
                p = puntos(s)
                ox, oy = onda(), onda()
                g.append(
                    Polygon([(x + ox(i * 0.4) * 0.5, y + oy(i * 0.4) * 0.5) for i, (x, y) in enumerate(p)]).buffer(
                        0.3
                    )
                )
                continue
            # corta en las esquinas: cada tramo es un gesto
            tr = [[s[0]]]
            for a, b in zip(s, s[1:]):
                va, vb = a.derivative(1), b.derivative(0)
                ang = abs(((atan2(vb.imag, vb.real) - atan2(va.imag, va.real) + 3.1416) % 6.2832) - 3.1416)
                if ang > 0.6:
                    tr.append([b])
                else:
                    tr[-1].append(b)
            for t2 in tr:
                q = []
                for e in t2:
                    k = 1 if isinstance(e, Line) else max(6, int(e.length() / 0.35))
                    q += [(e.point(i / k).real, e.point(i / k).imag) for i in range(k)]
                z = t2[-1].end
                q.append((z.real, z.imag))
                pincelada(q, 1.75 if t != "D" else 1.55)
    return SVG(f'<path d="{camino(unary_union(g))}" fill="#000" fill-rule="evenodd"/>')


def uno(k):
    ic = I[k]
    return k, linea(ic), solido(ic), linea(ic, 1.6, 0.28), mano(k, ic)


if __name__ == "__main__":
    dest = sys.argv[1]
    with ProcessPoolExecutor(6) as p:
        T = list(p.map(uno, I))
    for i, e in enumerate(("linea", "solido", "duotono", "mano"), 1):
        j = json.dumps({t[0]: t[i] for t in sorted(T)}, ensure_ascii=False, separators=(",", ":"))
        open(f"{dest}/iconos-{e}.json", "w").write(j)
        print(e, len(T), len(j) // 1024, "KB")
