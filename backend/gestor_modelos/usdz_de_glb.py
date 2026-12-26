"""Un USDZ con la misma forma y los mismos materiales que un GLB, para iPhone y la vista rápida de macOS.

El que escribe Sculta guarda un solo material por pieza: una torre con su tejado salía entera del color de la piedra. Aquí
cada trozo del GLB conserva el suyo. Dentro va un archivo de texto de USD, sin comprimir y alineado a 64 bytes, como pide
el formato.
"""
from __future__ import annotations

import io
import json
import re
import struct
import zipfile

NOMBRE = "objeto.usda"
_INDICE = {5121: ("B", 1), 5123: ("H", 2), 5125: ("I", 4)}


def convertir(glb: bytes) -> bytes:
    """`ValueError` si el GLB trae algo que no se sabe pasar."""
    try:
        n = struct.unpack_from("<I", glb, 12)[0]
        doc, datos = json.loads(glb[20:20 + n]), memoryview(glb)[28 + n:]
        return _empaquetar(_escena(doc, datos))
    except (KeyError, IndexError, TypeError, struct.error) as e:
        raise ValueError(f"GLB: {type(e).__name__}") from None


def _escena(doc: dict, datos: memoryview) -> str:
    materiales = doc.get("materials") or [{}]
    piezas = [_pieza(doc, datos, nodo, i) for i, nodo in enumerate(doc["nodes"]) if "mesh" in nodo]
    if not piezas:
        raise ValueError("GLB: sin mallas")
    return "\n".join(['#usda 1.0', '(', '    defaultPrim = "Objeto"', '    metersPerUnit = 1', '    upAxis = "Y"', ')', '',
                      'def Xform "Objeto" (', '    kind = "component"', ')', '{', '    def Scope "Materiales"', '    {',
                      *(_material(m, i) for i, m in enumerate(materiales)), '    }', *piezas, '}', ''])


def _material(m: dict, i: int) -> str:
    pbr = m.get("pbrMetallicRoughness") or {}
    r, g, b, a = pbr.get("baseColorFactor") or (1.0, 1.0, 1.0, 1.0)
    opaco = m.get("alphaMode", "OPAQUE") == "OPAQUE"
    fuerza = ((m.get("extensions") or {}).get("KHR_materials_emissive_strength") or {}).get("emissiveStrength", 1.0)
    luz = tuple(x * fuerza for x in m.get("emissiveFactor") or (0.0, 0.0, 0.0))
    return f'''        def Material "m{i}"
        {{
            token outputs:surface.connect = </Objeto/Materiales/m{i}/s.outputs:surface>
            def Shader "s"
            {{
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor = {_punto((r, g, b))}
                color3f inputs:emissiveColor = {_punto(luz)}
                float inputs:metallic = {_n(pbr.get("metallicFactor", 1.0))}
                float inputs:roughness = {_n(pbr.get("roughnessFactor", 1.0))}
                float inputs:opacity = {_n(1.0 if opaco else a)}
                token outputs:surface
            }}
        }}'''


def _pieza(doc: dict, datos: memoryview, nodo: dict, i: int) -> str:
    if "matrix" in nodo:
        raise ValueError("GLB: matriz")
    ordenes, valores = [], []
    if t := nodo.get("translation"):
        ordenes.append("xformOp:translate")
        valores.append(f"        double3 xformOp:translate = {_punto(t)}")
    if q := nodo.get("rotation"):
        ordenes.append("xformOp:orient")
        valores.append(f"        quatf xformOp:orient = {_punto((q[3], q[0], q[1], q[2]))}")
    if e := nodo.get("scale"):
        ordenes.append("xformOp:scale")
        valores.append(f"        float3 xformOp:scale = {_punto(e)}")
    if ordenes:
        valores.append(f"        uniform token[] xformOpOrder = [{', '.join(json.dumps(o) for o in ordenes)}]")
    nombre = re.sub(r"[^A-Za-z0-9_]", "_", str(nodo.get("name") or "pieza"))
    partes = [_malla(doc, datos, p, k) for k, p in enumerate(doc["meshes"][nodo["mesh"]]["primitives"])]
    return "\n".join([f'    def Xform "p{i}_{nombre}"', "    {", *valores, *partes, "    }"])


def _malla(doc: dict, datos: memoryview, parte: dict, k: int) -> str:
    if parte.get("mode", 4) != 4:
        raise ValueError("GLB: no son triángulos")
    puntos = _leer(doc, datos, parte["attributes"]["POSITION"], "f", 4, 3)
    normales = _leer(doc, datos, parte["attributes"]["NORMAL"], "f", 4, 3) if "NORMAL" in parte["attributes"] else ()
    letra, ancho = _INDICE[doc["accessors"][parte["indices"]]["componentType"]]
    indices = _leer(doc, datos, parte["indices"], letra, ancho, 1)
    if len(indices) % 3 or max(indices) * 3 >= len(puntos):
        raise ValueError("GLB: índices")
    caja = [_punto([f(puntos[e::3]) for e in range(3)]) for f in (min, max)]
    material = parte.get("material", 0)
    doble = bool((doc.get("materials") or [{}])[material].get("doubleSided"))
    lineas = [f'        def Mesh "t{k}" (', '            prepend apiSchemas = ["MaterialBindingAPI"]', "        )", "        {",
              f"            uniform bool doubleSided = {int(doble)}", f"            float3[] extent = [{', '.join(caja)}]",
              f"            int[] faceVertexCounts = [{', '.join(['3'] * (len(indices) // 3))}]",
              f"            int[] faceVertexIndices = [{', '.join(map(str, indices))}]", f"            point3f[] points = [{_puntos(puntos)}]"]
    if len(normales) == len(puntos):
        lineas += [f"            normal3f[] normals = [{_puntos(normales)}] (", '                interpolation = "vertex"', "            )"]
    return "\n".join([*lineas, '            uniform token subdivisionScheme = "none"',
                      f"            rel material:binding = </Objeto/Materiales/m{material}>", "        }"])


def _leer(doc: dict, datos: memoryview, indice: int, letra: str, ancho: int, cuantos: int) -> tuple:
    acceso = doc["accessors"][indice]
    vista = doc["bufferViews"][acceso["bufferView"]]
    if vista.get("byteStride") not in (None, ancho * cuantos) or type(acceso["count"]) is not int or acceso["count"] <= 0:
        raise ValueError("GLB: datos")
    return struct.unpack_from(f"<{acceso['count'] * cuantos}{letra}", datos, vista.get("byteOffset", 0) + acceso.get("byteOffset", 0))


def _n(x: float) -> str:
    return f"{float(x):.6g}"


def _punto(p) -> str:
    return "(" + ", ".join(map(_n, p)) + ")"


def _puntos(xyz: tuple) -> str:
    return ", ".join(_punto(xyz[i:i + 3]) for i in range(0, len(xyz), 3))


def _empaquetar(texto: str) -> bytes:
    ficha = zipfile.ZipInfo(NOMBRE, (1980, 1, 1, 0, 0, 0))
    relleno = -(30 + len(NOMBRE) + 4) % 64      # la cabecera de un ZIP mide 30, más el nombre y este campo
    ficha.extra = struct.pack("<HH", 0x1986, relleno) + bytes(relleno)
    salida = io.BytesIO()
    with zipfile.ZipFile(salida, "w", zipfile.ZIP_STORED) as z:
        z.writestr(ficha, texto)
    return salida.getvalue()
