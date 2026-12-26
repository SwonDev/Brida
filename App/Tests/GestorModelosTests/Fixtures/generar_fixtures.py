#!/usr/bin/env python3
"""Genera las tres fixtures GLB sintéticas del visor 3D que viven junto a esta carpeta.

Las tres son cubos de 1×1×1 con normales y UV por cara. `malla_texturizada` y
`malla_segmentada` llevan una textura de tablero de ajedrez (64×64, dos colores
fuertes) para que la evidencia visual muestre una textura reconocible; antes era
un PNG de 1×1 y las capturas no mostraban textura alguna. `malla_geometria` no
declara material: prueba la ruta de geometría sola.

Determinista: el mismo script produce los mismos bytes (JSON compacto, PNG con
zlib nivel 9). El fixture comprometido es el que usan las pruebas; regenerar
solo hace falta si cambia la geometría o la textura.
"""
import json
import os
import struct
import zlib

CARAS = [
    ((0, 0, 1), (1, 0, 0), (0, 1, 0)),
    ((0, 0, -1), (-1, 0, 0), (0, 1, 0)),
    ((1, 0, 0), (0, 0, -1), (0, 1, 0)),
    ((-1, 0, 0), (0, 0, 1), (0, 1, 0)),
    ((0, 1, 0), (1, 0, 0), (0, 0, -1)),
    ((0, -1, 0), (1, 0, 0), (0, 0, 1)),
]


def cube():
    """24 vértices (uno por cara y esquina), normales por cara y UV 0..1 por cara."""
    posiciones, normales, uvs, indices = [], [], [], []
    for n, u, v in CARAS:
        base = len(posiciones)
        for su, sv in ((0, 0), (1, 0), (1, 1), (0, 1)):
            posiciones.append([n[c] * 0.5 + u[c] * (su - 0.5) + v[c] * (sv - 0.5) for c in range(3)])
            normales.append(list(n))
            uvs.append([su, sv])
        indices += [base, base + 1, base + 2, base, base + 2, base + 3]
    return posiciones, normales, uvs, indices


def png_ajedrez(lado=64, celda=8, ca=(200, 30, 30), cb=(240, 240, 240)):
    filas = bytearray()
    for y in range(lado):
        filas.append(0)
        for x in range(lado):
            filas += bytes(ca if (x // celda + y // celda) % 2 == 0 else cb)

    def bloque(tipo, datos):
        return (struct.pack(">I", len(datos)) + tipo + datos
                + struct.pack(">I", zlib.crc32(tipo + datos) & 0xFFFFFFFF))

    cabecera = struct.pack(">IIBBBBB", lado, lado, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + bloque(b"IHDR", cabecera)
            + bloque(b"IDAT", zlib.compress(bytes(filas), 9)) + bloque(b"IEND", b""))


def _f32(valores, ancho):
    planos = [c for fila in valores for c in fila[:ancho]]
    return struct.pack("<%df" % len(planos), *planos)


def _u16(valores):
    return struct.pack("<%dH" % len(valores), *valores)


def glb(doc, binario):
    js = json.dumps(doc, separators=(",", ":")).encode("utf-8")
    js += b" " * ((4 - len(js) % 4) % 4)
    bin_p = binario + b"\x00" * ((4 - len(binario) % 4) % 4)
    cuerpo = (struct.pack("<II", len(js), 0x4E4F534A) + js
              + struct.pack("<II", len(bin_p), 0x004E4942) + bin_p)
    return struct.pack("<III", 0x46546C67, 2, 12 + len(cuerpo)) + cuerpo


def escribir(nombre, texturizada, segmentada):
    posiciones, normales, uvs, indices = cube()
    bloques = [_f32(posiciones, 3), _f32(normales, 3), _f32(uvs, 2), _u16(indices)]
    objetivos = [34962, 34962, 34962, 34963]
    if texturizada:
        bloques.append(png_ajedrez())
        objetivos.append(None)
    binario = b"".join(bloques)
    vistas, desplazamiento = [], 0
    for datos, objetivo in zip(bloques, objetivos):
        vista = {"buffer": 0, "byteOffset": desplazamiento, "byteLength": len(datos)}
        if objetivo is not None:
            vista["target"] = objetivo
        vistas.append(vista)
        desplazamiento += len(datos)
    primitivas = [{"attributes": {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2}, "indices": 3}]
    if texturizada:
        primitivas[0]["material"] = 0
    doc = {
        "asset": {"version": "2.0", "generator": "glb-fixture"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0, "name": "malla-0"}],
        "meshes": [{"name": "malla", "primitives": primitivas}],
        "bufferViews": vistas,
        "accessors": [
            {"bufferView": 0, "componentType": 5126, "type": "VEC3", "count": 24,
             "min": [-0.5, -0.5, -0.5], "max": [0.5, 0.5, 0.5]},
            {"bufferView": 1, "componentType": 5126, "type": "VEC3", "count": 24},
            {"bufferView": 2, "componentType": 5126, "type": "VEC2", "count": 24},
            {"bufferView": 3, "componentType": 5123, "type": "SCALAR", "count": 36},
        ],
        "buffers": [{"byteLength": len(binario)}],
    }
    if texturizada:
        doc["materials"] = [{"name": "material", "doubleSided": True,
                             "pbrMetallicRoughness": {"baseColorTexture": {"index": 0},
                                                      "metallicFactor": 0.0, "roughnessFactor": 0.9}}]
        doc["textures"] = [{"sampler": 0, "source": 0}]
        doc["samplers"] = [{"magFilter": 9729, "minFilter": 9729}]
        doc["images"] = [{"mimeType": "image/png", "bufferView": 4}]
    if segmentada:
        # segunda malla sin material sobre los mismos accessors de vértice
        doc["meshes"].append({"name": "malla-b",
                              "primitives": [{"attributes": {"POSITION": 0, "NORMAL": 1}, "indices": 3}]})
        doc["nodes"].append({"mesh": 1, "name": "malla-1"})
        doc["scenes"][0]["nodes"].append(1)
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), nombre), "wb") as f:
        f.write(glb(doc, binario))


if __name__ == "__main__":
    escribir("malla_geometria.glb", texturizada=False, segmentada=False)
    escribir("malla_texturizada.glb", texturizada=True, segmentada=False)
    escribir("malla_segmentada.glb", texturizada=True, segmentada=True)
    print("fixtures generadas")