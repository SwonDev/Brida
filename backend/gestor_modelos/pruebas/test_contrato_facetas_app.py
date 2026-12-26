"""Test de contrato: facetas publicadas vs el contrato Swift de la app (solo lectura).

El backend publica facetas dentro de los documentos de la búsqueda semántica
(`buscar-semantico`); la app de escritorio decodifica cada documento con
`JSONDecoder` estricto (`FacetasDocumento` en
`App/Sources/GestorModelosCore/Contratos/Retencion.swift`). Si el backend publica un
valor de un tipo distinto al que decodifica la app —un «sin dato» string en un campo
Bool o Double—, la app rechaza toda la respuesta.

Este test lee el contrato Swift (solo lectura, sin compilar ni ejecutar la app) y
valida que las facetas publicadas por el mismo camino que usa `busqueda_semantica`
(extractores + filtro de None) caben en ese contrato: tipos coherentes por clave,
claves desconocidas restringidas a una lista explícita (si la app añade claves, el
test falla y fuerza revisión), y «sin dato» solo en facetas de texto.

La ruta de la app se toma de `GESTOR_APP_ROOT` o del defecto `~/AI/gestor-modelos-app`;
si el fichero no existe, el test falla explícitamente (nunca se omite).
"""
from __future__ import annotations

import json
import os
import pwd
import re
import unittest
from pathlib import Path

from gestor_modelos import modelo_metadatos

# Claves que el backend puede publicar y que la app aún no decodifica (el contrato
# espera que la app ignore claves desconocidas; aquí se restringen a esta lista para
# que un cambio de contrato sea visible).
_CLAVES_DESCONOCIDAS = frozenset({
    "parametros_totales", "parametros_activos", "contexto", "arquitectura",
    "nombre", "creador",
})

_TIPO_A_CLASE = {"String": str, "Bool": bool, "Double": (int, float), "Int": (int, float)}


def _ruta_contrato_swift() -> str:
    propia = Path(__file__).resolve().parents[3]
    root = os.environ.get("GESTOR_APP_ROOT") or (
        propia if (propia / "App/Sources").is_dir() else os.path.join(pwd.getpwuid(os.getuid()).pw_dir, "AI", "gestor-modelos-app"))
    root = os.path.expanduser(root)
    ruta = os.path.join(root, "App", "Sources", "GestorModelosCore", "Contratos", "Retencion.swift")
    if not os.path.isfile(ruta):
        raise AssertionError(
            f"contrato de la app no encontrado: {ruta} (definir GESTOR_APP_ROOT o colocar la app ahí)"
        )
    return ruta


def _parsear_contrato(ruta_swift: str):
    """Extrae {nombre de clave Swift: tipo Python} y {clave JSON: tipo Python} del contrato."""
    with open(ruta_swift, encoding="utf-8") as f:
        fuente = f.read()
    inicio = fuente.index("public struct FacetasDocumento")
    fin = fuente.index("\npublic struct", inicio)
    bloque = fuente[inicio:fin]

    tipos: dict[str, str] = {}
    for linea in bloque.splitlines():
        linea = linea.strip()
        if not linea.startswith("public var"):
            continue
        for m in re.finditer(r"([A-Za-z_]\w*)\s*:\s*([A-Za-z_]\w*)\??", linea):
            tipos[m.group(1)] = m.group(2)
    if not tipos:
        raise AssertionError(f"no se parsearon campos en FacetasDocumento ({ruta_swift})")

    enum_inicio = bloque.index("public enum CodingKeys")
    enum_fin = bloque.index("\n}", enum_inicio)
    enum = bloque[enum_inicio:enum_fin]
    claves_json: dict[str, str] = {}
    for linea in enum.splitlines():
        linea = linea.strip()
        if not linea.startswith("case"):
            continue
        # Linea "case ": la lista de casos puede tener el nombre simple o raw encabe.
        for m in re.finditer(r'([A-Za-z_]\w*)(?:\s*=\s*"([^"]+)")?', linea[4:].strip()):
            nombre_swift = m.group(1)
            raw = m.group(2) or nombre_swift
            tipo = tipos.get(nombre_swift)
            if tipo is None:
                raise AssertionError(f"case {nombre_swift!r} sin tipo parseado en FacetasDocumento")
            claves_json[raw] = tipo
    if len(claves_json) != len(tipos):
        raise AssertionError(
            f"casos del CodingKeys ({len(claves_json)}) no cuadran con campos ({len(tipos)})"
        )
    return claves_json


def _filtro_busqueda_semantica(facetas: dict) -> dict:
    """El mismo filtro de publicación que usa busqueda_semantica (documentos)."""
    return {k: v for k, v in facetas.items() if v is not None}


def _facetas_inventario_minimo() -> dict:
    spec = {"motor": "llamacpp", "contexto": 131072, "vision": False, "pesos_gib": 12.5}
    return _filtro_busqueda_semantica(modelo_metadatos.extraer_inventario(spec))


def _facetas_recomendado_minimo() -> dict:
    cand = {"repo": "Qwen/X", "formato": "mlx", "memoria_gib": 9.3}
    return _filtro_busqueda_semantica(modelo_metadatos.extraer_recomendado(cand, None))


def _facetas_recomendado_completo() -> dict:
    cand = {
        "repo": "Qwen/Qwen3.5-0.8B-MLX",
        "formato": "mlx",
        "vision": False,
        "motor": "mlx-serve",
        "cuantizacion": "4bit",
        "contexto": 131072,
        "memoria_gib": 9.3,
        "licencia": "mit",
        "parametros": 7893392800,
    }
    return _filtro_busqueda_semantica(modelo_metadatos.extraer_recomendado(cand, 30.0))


class ContratoFacetasApp(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.claves_swift = _parsear_contrato(_ruta_contrato_swift())
        cls.casos = {
            "inventario": _facetas_inventario_minimo(),
            "recomendado_minimo": _facetas_recomendado_minimo(),
            "recomendado_completo": _facetas_recomendado_completo(),
        }

    def test_contrato_parseado_y_no_vacio(self):
        self.assertGreaterEqual(
            len(self.claves_swift), 9,
            f"el contrato Swift solo parseó {len(self.claves_swift)} claves (esperaba ≥ 9)",
        )
        # Claves observadas en el contrato: verifican que el parseo cayó en el struct correcto.
        for clave in ("fabricante", "formato", "moe", "cabe", "cabe_fuente", "tamano_gib"):
            self.assertIn(clave, self.claves_swift, f"la clave {clave!r} falta en el contrato Swift")

    def test_tipos_coherentes_en_todas_las_claves_conocidas(self):
        for nombre, facetas in self.casos.items():
            for clave, valor in facetas.items():
                if clave not in self.claves_swift:
                    continue
                tipo = self.claves_swift[clave]
                self._assert_tipo_coherente(nombre, clave, tipo, valor)

    def test_claves_desconocidas_restringidas_a_lista_explicita(self):
        for nombre, facetas in self.casos.items():
            for clave in facetas:
                if clave not in self.claves_swift:
                    self.assertIn(
                        clave, _CLAVES_DESCONOCIDAS,
                        f"{nombre}: la clave {clave!r} no está en el contrato Swift ni en la lista "
                        f"explícita de claves desconocidas — la app ganó una faceta (alinear el contrato)",
                    )

    def test_ninguna_faceta_bool_o_numerica_publica_sin_dato(self):
        for nombre, facetas in self.casos.items():
            for clave, valor in facetas.items():
                if clave in self.claves_swift and self.claves_swift[clave] in ("Bool", "Double", "Int"):
                    self.assertNotEqual(
                        valor, "sin dato",
                        f"{nombre}: la faceta {clave!r} (tipo {self.claves_swift[clave]}) "
                        f"publica la cadena «sin dato» — la app decodifica Bool/Double",
                    )

    def test_minimos_publican_sin_dato_solo_en_facetas_de_texto(self):
        # El caso mínimo publica «sin dato» solo en facetas de texto que la app decodifica.
        for nombre, facetas in self.casos.items():
            for clave, valor in facetas.items():
                if valor == "sin dato":
                    self.assertIn(
                        clave, self.claves_swift,
                        f"{nombre}: «sin dato» en la clave {clave!r} (no está en el contrato Swift)",
                    )
                    self.assertEqual(
                        self.claves_swift[clave], "String",
                        f"{nombre}: «sin dato» en la faceta {clave!r} (tipo {self.claves_swift[clave]}, "
                        f"no String) — la app espera null",
                    )

    def test_round_trip_json(self):
        for nombre, facetas in self.casos.items():
            crudo = json.dumps(facetas)
            self.assertEqual(
                json.loads(crudo), facetas,
                f"{nombre}: las facetas publicadas no sobreviven al round-trip JSON — "
                f"la app las decodifica por JSON",
            )

    def _assert_tipo_coherente(self, nombre: str, clave: str, tipo: str, valor):
        self.assertIn(tipo, _TIPO_A_CLASE,
                      f"{nombre}: tipo Swift desconocido «{tipo}» para la clave {clave!r}")
        clase = _TIPO_A_CLASE[tipo]
        self.assertIsInstance(valor, clase,
                              f"{nombre}: la clave {clave!r} (tipo «{tipo}») publica "
                              f"{type(valor).__name__} ({valor!r})")
        if tipo == "Bool":
            self.assertIsInstance(valor, bool, f"{nombre}: {clave!r} debe ser Bool real")
        if tipo in ("Double", "Int"):
            self.assertNotIsInstance(valor, bool, f"{nombre}: {clave!r} no puede ser bool")


if __name__ == "__main__":
    unittest.main()
