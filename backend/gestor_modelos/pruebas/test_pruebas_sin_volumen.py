"""Contrato anti-regresión: ninguna prueba puede condicionar su ejecución a la biblioteca de modelos real.

Las pruebas corren siempre contra una biblioteca temporal bajo el aislamiento de pruebas (GESTOR_PRUEBA y,
cuando hacen falta raíces de datos, GESTOR_PRUEBA_RAIZ), con o sin el volumen de datos del usuario montado.
Un `skipUnless`/`skipIf`/`skipTest` cuya condición o motivo sea la ausencia de esa biblioteca real oculta
pruebas en un Mac nuevo o en CI: este archivo escanea todos los `test_*.py` del backend y de la app y
falla si encuentra una omisión así. Las omisiones justificadas (pesos reales, binarios externos, red)
no nombran el volumen ni su montaje.

Las cadenas de la lista negra viven aquí a propósito: son el propio anti-regresión. Los fragmentos
sintéticos de las pruebas unitarias reproducen las omisiones que el contrato debe detectar.
"""
from __future__ import annotations

import ast
import unittest
from pathlib import Path

# La lista negra es el propio anti-regresión: estas palabras en la condición o el motivo de una omisión
# delatan que la prueba depende de la biblioteca de modelos real del usuario.
PALABRAS_CONDICION = ("nvme", "/volumes/")
PALABRAS_MOTIVO = ("biblioteca", "/volumes/", "montado")

# Llamadas que omiten una prueba: con condición (skipUnless/skipIf) y sólo con motivo (skip/skipTest/SkipTest).
_ATTRS_CONDICION = ("skipUnless", "skipIf")
_ATTRS_MOTIVO = ("skip", "skipTest", "SkipTest")


def _constantes_modulo(arbol, fuente):
    """Asignaciones de módulo de un solo nombre: el valor si son cadena; si no, el segmento de fuente.

    Así una condición indirecta (`OK = os.path.isdir(rutas.NVME)`) queda expuesta al análisis: el nombre
    `OK` solo no delata nada, pero su asignación sí (la palabra `nvme` la marca).
    """
    constantes = {}
    for nodo in arbol.body:
        if not (isinstance(nodo, ast.Assign) and len(nodo.targets) == 1
                and isinstance(nodo.targets[0], ast.Name)):
            continue
        valor = nodo.value
        if isinstance(valor, ast.Constant) and isinstance(valor.value, str):
            constantes[nodo.targets[0].id] = valor.value
        else:
            segmento = ast.get_source_segment(fuente, valor)
            if segmento:
                constantes[nodo.targets[0].id] = segmento
    return constantes


def _texto(nodo, fuente, constantes):
    """El texto de un nodo: el valor de un literal de cadena; si es un nombre, su constante de módulo."""
    if isinstance(nodo, ast.Constant) and isinstance(nodo.value, str):
        return nodo.value
    if isinstance(nodo, ast.Name) and nodo.id in constantes:
        return constantes[nodo.id]
    return ast.get_source_segment(fuente, nodo) or ""


def _motivo_de(nodo):
    """args[1] en skipUnless/skipIf y args[0] en skip/skipTest/SkipTest; si no, la keyword reason/msg."""
    if nodo.args:
        return nodo.args[0]
    return next((kw.value for kw in nodo.keywords if kw.arg in ("reason", "msg")), None)


def _violaciones(nombre, fuente):
    """Omisiones condicionadas a la biblioteca real en `fuente` (código fuente de `nombre`).

    Devuelve una lista de mensajes, vacía si la fuente está limpia. Pura: no toca el disco.
    """
    arbol = ast.parse(fuente, filename=nombre)
    constantes = _constantes_modulo(arbol, fuente)
    encontradas = []

    def revisar(palabras, texto, nodo, que):
        if not texto:
            return
        bajo = texto.lower()
        for palabra in palabras:
            if palabra in bajo:
                encontradas.append(
                    f"{nombre}:{nodo.lineno}: {que} {texto!r} depende de la biblioteca real ({palabra!r})")
                return

    def omite(nodo):
        return (isinstance(nodo, ast.Call) and isinstance(nodo.func, ast.Attribute)
                and nodo.func.attr in _ATTRS_MOTIVO)

    for nodo in ast.walk(arbol):
        if not isinstance(nodo, ast.Call):
            continue
        func = nodo.func
        if isinstance(func, ast.Attribute):
            attr = func.attr
            if attr in _ATTRS_CONDICION and nodo.args:
                revisar(PALABRAS_CONDICION, _texto(nodo.args[0], fuente, constantes), nodo, "la condición")
                motivo = nodo.args[1] if len(nodo.args) >= 2 else _motivo_de(nodo)
                if motivo is not None:
                    revisar(PALABRAS_MOTIVO, _texto(motivo, fuente, constantes), nodo, "el motivo")
            elif attr in _ATTRS_MOTIVO:
                motivo = _motivo_de(nodo)
                if motivo is not None:
                    revisar(PALABRAS_MOTIVO, _texto(motivo, fuente, constantes), nodo, "el motivo")
        elif isinstance(func, ast.Name) and func.id == "SkipTest":
            motivo = _motivo_de(nodo)
            if motivo is not None:
                revisar(PALABRAS_MOTIVO, _texto(motivo, fuente, constantes), nodo, "el motivo")

    # Un `if` cuyo cuerpo omite: la condición del `if` es la que esconde la prueba.
    for nodo in ast.walk(arbol):
        if isinstance(nodo, ast.If):
            ramas = list(nodo.body) + list(nodo.orelse)
            if any(omite(hijo) for rama in ramas for hijo in ast.walk(rama)):
                revisar(PALABRAS_CONDICION, _texto(nodo.test, fuente, constantes), nodo,
                        "la condición del `if`")

    return encontradas


def _archivos_de_pruebas():
    """Todos los `test_*.py` del backend y de la app."""
    raiz = Path(__file__).resolve().parents[3]
    for directorio in (raiz / "backend" / "gestor_modelos" / "pruebas",
                       raiz / "App" / "mcp" / "pruebas"):
        if directorio.is_dir():
            yield from sorted(directorio.glob("test_*.py"))


class TestViolaciones(unittest.TestCase):
    def _viol(self, fuente):
        return _violaciones("prueba_sintetica.py", fuente)

    def test_skipunless_por_biblioteca_real(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "class T(unittest.TestCase):\n"
            "    @unittest.skipUnless(os.path.isdir(NVME), 'la biblioteca no está montada')\n"
            "    def test_x(self):\n"
            "        pass\n"
        )
        self.assertTrue(self._viol(fuente))

    def test_if_con_skiptest_por_montaje(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "class T(unittest.TestCase):\n"
            "    def test_x(self):\n"
            "        if not os.path.isdir(PRUEBAS_NVME):\n"
            "            self.skipTest('el almacenamiento de datos no está montado')\n"
        )
        self.assertTrue(self._viol(fuente))

    def test_if_condicion_nombra_la_biblioteca(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "class T(unittest.TestCase):\n"
            "    def test_x(self):\n"
            "        if not os.path.isdir(rutas.NVME):\n"
            "            self.skipTest('sin biblioteca')\n"
        )
        violaciones = self._viol(fuente)
        self.assertTrue(violaciones)
        self.assertTrue(any("la condición del `if`" in v for v in violaciones))

    def test_raise_skiptest_por_montaje(self):
        fuente = (
            "import unittest\n"
            "def f():\n"
            "    raise unittest.SkipTest('el volumen de datos no está montado')\n"
        )
        self.assertTrue(self._viol(fuente))

    def test_skipunless_con_ruta_de_volumen(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "class T(unittest.TestCase):\n"
            "    @unittest.skipUnless(os.path.isdir('/Volumes/datos/modelos'), 'el volumen no está montado')\n"
            "    def test_x(self):\n"
            "        pass\n"
        )
        self.assertTrue(self._viol(fuente))

    def test_motivo_en_constante_de_módulo(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "MOTIVO = 'el volumen de la biblioteca no está montado'\n"
            "class T(unittest.TestCase):\n"
            "    @unittest.skipUnless(os.path.isdir(ALGO), MOTIVO)\n"
            "    def test_x(self):\n"
            "        pass\n"
        )
        violaciones = self._viol(fuente)
        self.assertTrue(violaciones)
        self.assertTrue(any("el motivo" in v for v in violaciones))

    def test_omision_justificada_no_viola(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "class T(unittest.TestCase):\n"
            "    @unittest.skipUnless(os.path.isfile(BIN), 'requiere el binario real')\n"
            "    def test_x(self):\n"
            "        pass\n"
        )
        self.assertEqual(self._viol(fuente), [])

    def test_if_justificado_no_viola(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "class T(unittest.TestCase):\n"
            "    def test_x(self):\n"
            "        if not os.path.isfile(BIN):\n"
            "            self.skipTest('requiere el binario real')\n"
        )
        self.assertEqual(self._viol(fuente), [])

    def test_condicion_indirecta_por_biblioteca_si_viola(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "OK = os.path.isdir(rutas.NVME)\n"
            "class T(unittest.TestCase):\n"
            "    @unittest.skipUnless(OK, 'sin biblioteca de modelos')\n"
            "    def test_x(self):\n"
            "        pass\n"
        )
        violaciones = self._viol(fuente)
        self.assertTrue(violaciones)
        self.assertTrue(any("la condición" in v for v in violaciones))

    def test_condicion_indirecta_justificada_no_viola(self):
        fuente = (
            "import os\n"
            "import unittest\n"
            "HAY = os.path.isfile(BIN)\n"
            "class T(unittest.TestCase):\n"
            "    @unittest.skipUnless(HAY, 'requiere el binario real')\n"
            "    def test_x(self):\n"
            "        pass\n"
        )
        self.assertEqual(self._viol(fuente), [])


class TestArbolDePruebas(unittest.TestCase):
    def test_ninguna_prueba_esconde_su_ejecucion(self):
        archivos = list(_archivos_de_pruebas())
        self.assertTrue(archivos, "no se encontró ningún archivo de pruebas que escanear")
        violaciones = []
        for ruta in archivos:
            violaciones.extend(_violaciones(str(ruta), ruta.read_text(encoding="utf-8")))
        self.assertEqual(violaciones, [],
                         "omisiones condicionadas a la biblioteca real:\n  " + "\n  ".join(violaciones))


if __name__ == "__main__":
    unittest.main()