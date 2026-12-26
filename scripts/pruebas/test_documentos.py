#!/usr/bin/env python3
"""Los documentos que lee la gente dicen lo mismo en español, inglés y chino, y sus enlaces llevan a algún sitio.

Compara lo que no se traduce: apartados, puntos de las listas, filas de tabla, bloques de código, rutas y direcciones. En el
repositorio público el documento sin idioma en el nombre es el inglés; por eso se buscan por nombre y no por idioma.
"""
from __future__ import annotations

import re
import unicodedata
import unittest
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[2]
NOMBRES = ("README", "CONTRIBUTING", "SECURITY", "CHANGELOG", "INSTALL", "PRIVACY", "MANUAL")
IDIOMA = r"(?:\.(?:es|en|zh-Hans))?"
VALLA = re.compile(r"^ *```(\w*)\n(.*?)^ *```", re.M | re.S)
ENLACE = re.compile(r"\]\(([^)\s]+)\)|\b(?:src|srcset)=\"([^\"]+)\"")


def versiones(nombre: str) -> dict[str, str]:
    rutas = [p for carpeta in (RAIZ, RAIZ / "docs") for p in sorted(carpeta.glob(f"{nombre}*.md"))
             if re.fullmatch(rf"{nombre}{IDIOMA}\.md", p.name)]
    return {str(p.relative_to(RAIZ)): p.read_text(encoding="utf-8") for p in rutas}


def ancla(titulo: str) -> str:
    """El ancla que pone GitHub a un título."""
    return re.sub(r"[^\w\- ]", "", titulo.strip().lower()).replace(" ", "-")


def huella(texto: str) -> dict[str, object]:
    """Lo que tiene que coincidir entre idiomas."""
    sin_codigo = VALLA.sub("", texto)
    # Lo que va entre < > es un nombre que pone quien lee, y se traduce.
    fijos = {re.sub(r"<[^>]*>", "<>", c) for c in re.findall(r"`([^`\n]+)`", sin_codigo) if not re.search(r"<!--|\{", c)}
    enlaces = [a or b for a, b in ENLACE.findall(sin_codigo)]
    return {
        "apartados": [len(m) for m in re.findall(r"^(#+) ", sin_codigo, re.M)],
        "puntos de lista por apartado": [len(re.findall(r"^ *(?:[-*]|\d+\.) ", parte, re.M)) for parte in re.split(r"^#+ .*$", sin_codigo, flags=re.M)],
        "filas de tabla": len(re.findall(r"^\|", sin_codigo, re.M)),
        "órdenes": [cuerpo for lengua, cuerpo in VALLA.findall(texto) if lengua != "mermaid"],
        "código": sorted(fijos),
        "enlaces propios": sorted(re.sub(rf"{IDIOMA}\.md(#.*)?$|-(?:es|en|zh)-", "", e) for e in enlaces if not e.startswith(("http", "#"))),
    }


class MismoContenido(unittest.TestCase):
    maxDiff = None

    def test_cada_documento_dice_lo_mismo_en_los_tres_idiomas(self):
        for nombre in NOMBRES:
            textos = versiones(nombre)
            self.assertEqual(len(textos), 3, nombre)
            (primero, base), *otros = textos.items()
            for archivo, texto in otros:
                for que, valor in huella(texto).items():
                    with self.subTest(archivo=archivo, que=que):
                        self.assertEqual(valor, huella(base)[que], f"{archivo} no coincide con {primero}")

    def test_los_enlaces_y_sus_anclas_existen(self):
        for nombre in NOMBRES:
            for archivo, texto in versiones(nombre).items():
                for a, b in ENLACE.findall(VALLA.sub("", texto)):
                    destino, _, marca = (a or b).partition("#")
                    if re.match(r"[a-z]+:", destino):
                        continue
                    ruta = (RAIZ / archivo).parent / destino if destino else RAIZ / archivo
                    with self.subTest(archivo=archivo, enlace=a or b):
                        self.assertTrue(ruta.exists())
                        if marca:
                            titulos = re.findall(r"^#+ (.+)$", VALLA.sub("", ruta.read_text(encoding="utf-8")), re.M)
                            self.assertIn(marca, {ancla(t) for t in titulos})

    def test_la_negrita_se_cierra(self):
        """Junto a un carácter chino, una negrita que empieza o acaba en un signo («…», «）») deja los asteriscos a la vista."""
        def clase(c: str) -> str:
            return "hueco" if not c.strip() else "signo" if unicodedata.category(c)[0] in "PS" else "letra"

        for nombre in NOMBRES:
            for archivo, texto in versiones(nombre).items():
                limpio = VALLA.sub("", texto)
                for m in re.finditer(r"\*\*([^*\n]+(?:\n[^*\n]+)?)\*\*", limpio):
                    antes, despues = limpio[m.start() - 1:m.start()], limpio[m.end():m.end() + 1]
                    with self.subTest(archivo=archivo, negrita=m[0]):
                        self.assertFalse(clase(m[1][0]) == "signo" and clase(antes) == "letra")
                        self.assertFalse(clase(m[1][-1]) == "signo" and clase(despues) == "letra")

    def test_cada_documento_enlaza_con_los_otros_idiomas(self):
        for nombre in set(NOMBRES) - {"MANUAL"}:  # el manual viaja dentro de la app, que ya está en el idioma de quien la usa
            textos = versiones(nombre)
            for archivo, texto in textos.items():
                for otro in set(textos) - {archivo}:
                    self.assertIn(f"]({Path(otro).name})", texto.split("\n## ", 1)[0], archivo)


if __name__ == "__main__":
    unittest.main()
