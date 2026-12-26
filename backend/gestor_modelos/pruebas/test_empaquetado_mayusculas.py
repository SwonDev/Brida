"""Ninguna ruta del bundle difiere de otra solo en mayúsculas.

En APFS sin distinción de mayúsculas, `Contents/MacOS/brida` y `Contents/MacOS/Brida` son el mismo archivo: copiar
el binario Rust `brida` junto al ejecutable de la App lo sustituiría. La prueba lee las rutas que `App/empaquetar.sh`
escribe bajo `$APP/Contents/` y las del backend que se incrusta en `Contents/Resources/backend` (las versionadas), y
falla si dos de ellas, o sus carpetas, solo se distinguen por las mayúsculas. Las rutas con variables no se pueden
resolver y no cuentan.
"""

import os
import re
import subprocess
import unittest

RAIZ = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
EMPAQUETAR = os.path.join(RAIZ, "App", "empaquetar.sh")
RE_DESTINO = re.compile(r"\$APP/(Contents/[A-Za-z0-9_./-]*)")


def rutas_del_script(texto: str) -> set[str]:
    return {m.group(1).rstrip("/") for m in RE_DESTINO.finditer(texto)}


def rutas_del_backend() -> set[str]:
    salida = subprocess.run(["git", "-C", RAIZ, "ls-files", "--", "backend"], capture_output=True, text=True,
                            check=True).stdout
    return {"Contents/Resources/" + linea for linea in salida.splitlines() if linea}


def colisiones(rutas: set[str]) -> list[tuple[str, str]]:
    """Pares de rutas distintas (o de sus carpetas) que solo difieren en mayúsculas."""
    todas = set()
    for ruta in rutas:
        partes = ruta.split("/")
        todas.update("/".join(partes[:i]) for i in range(1, len(partes) + 1))
    vistas: dict[str, str] = {}
    pares = []
    for ruta in sorted(todas):
        otra = vistas.setdefault(ruta.casefold(), ruta)
        if otra != ruta:
            pares.append((otra, ruta))
    return pares


class EmpaquetadoSinColisiones(unittest.TestCase):
    def setUp(self):
        with open(EMPAQUETAR, encoding="utf-8") as f:
            self.script = f.read()

    def test_el_script_y_el_backend_no_tienen_rutas_que_solo_difieran_en_mayusculas(self):
        rutas = rutas_del_script(self.script) | rutas_del_backend()
        self.assertIn("Contents/MacOS/Brida", rutas)
        self.assertEqual(colisiones(rutas), [])

    def test_copiar_brida_junto_al_ejecutable_de_la_app_se_detecta(self):
        mutado = self.script + '\ncp "$BIN_RUST" "$APP/Contents/MacOS/brida"\n'
        self.assertIn(("Contents/MacOS/Brida", "Contents/MacOS/brida"), colisiones(rutas_del_script(mutado)))

    def test_brida_en_helpers_no_colisiona(self):
        mutado = self.script + '\ncp "$BIN_RUST" "$APP/Contents/Helpers/brida"\n'
        self.assertEqual(colisiones(rutas_del_script(mutado) | rutas_del_backend()), [])


if __name__ == "__main__":
    unittest.main()
