"""Allowlist única de órdenes app↔CLI.

La tabla canónica vive en `modelos-control` (`ORDENES_APP`): una fila por forma
que la app puede emitir, con su contrato de frontera. Esta prueba la contrasta
con las tres puntas y reutiliza la guarda de `test_app_ejecutar`: la tabla Swift
productora, la puerta y la ayuda del CLI, y el consumidor `app_api`. Cualquier
deriva (forma, contrato o ayuda) hace fallar la prueba.
"""

from __future__ import annotations

import ast
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import test_app_ejecutar as guarda   # noqa: E402
from gestor_modelos.pruebas.test_app_ejecutar import FORMAS_CONVERSION_MCODE  # noqa: E402

CONTROL = os.environ.get("GESTOR_CONTROL") or guarda.entorno.binario_repositorio("modelos-control")
CONTRATOS = frozenset({"json", "json-stdin", "json+stdin", "json-directo", "texto"})
# Contratos de `sondas.py` documentados para la app pero que `OrdenBackend` aún no emite: no
# están en ORDENES_APP y la puerta debe seguir aceptándolos. Cualquier otro verbo de la puerta
# fuera de la tabla es una segunda lista de formas y falla la prueba.
VERBOS_HEREDADOS = frozenset({"sondear", "playground"})
# Operaciones públicas del CLI que no tienen consumidor en la app: la vista acepta la licencia directamente y lee lo
# guardado de X de su propio archivo y X con su navegador; el Asistente sí las lanza.
VERBOS_CLI_SOLO = frozenset({"licencia-modelo", "x-guardados", "x-leer"})
# Exigen la firma de la clave de operador, que la app no tiene: son órdenes de terminal. El CLI las
# despacha y la ayuda las documenta, pero ni ORDENES_APP ni `OrdenBackend` las declaran. El valor es
# el rechazo propio de cada orden ante un objeto vacío: demuestra que llegó a su función.
ORDENES_OPERADOR = {
    ("firma", "brida", "revocar", "--json-stdin"):
        "campos: version_contrato, huella_clave, confirmacion",
    ("firma", "brida", "alcance", "asignar", "--json-stdin"):
        "campos: version_contrato, huella_clave, ambito, acciones, caduca_el, confirmacion, sello?",
    ("firma", "brida", "recuperar", "--json-stdin"):
        "campos: version_contrato, clave_publica, confirmacion",
    ("firma", "nonces", "reparar", "--json-stdin"):
        "campos: version_contrato, confirmacion",
}
# Valores concretos para los huecos <…> de la tabla: solo deben superar la
# validación de forma de la puerta; los efectos están sustituidos por dobles.
VALORES = {
    "<id>": "prueba",
    "<puerto>": "8821",
    "<n>": "42",
    "<días>": "42",
    "<servidor>": "prueba",
    "<entrada>": '{"origen":"otro"}',
    "<instancia>": "prueba",
    "<accion>": "arrancar",   # Arrancar|parar|reiniciar de servidor-motor
    "<proveedor>": "hf",
    "<campo>": "ttl",
    "<valor>": "off",
    "<modelo>": "m",
    "<motor>": "m",
    "<nivel>": "alto",
    "<repo>": "org/modelo",
    "<operación>": "respaldar",
    "<motivo>": "abrir-estudio",
    "<ruta>": "prueba.png",   # Ruta de imagen de describir-imagen
    "<versión>": "000000000000@000000000000",   # commit@sha de la candidata a activar
    "<identificador>": "brida-listas-prueba-000000000000-000000000000",   # identificador de la lista compilada en esa candidata
    "<componente>": "prueba",   # Id de componente para base estado-version
    "<version>": "3.12.16",     # Versión a comprobar para base estado-version
    "<capacidades>": "tts",
    "<licencias>": "una-licencia",
    "<pieza>": "prueba",   # herramienta de base instalar
    "<inicio>": "8830",   # al revés a propósito: ninguna prueba cambia el rango
    "<fin>": "8820",
}


def _normal(forma) -> tuple[str, ...]:
    """Una forma con huecos vale lo mismo venga de la tabla o de Swift."""
    return tuple("<v>" if token.startswith("<") and token.endswith(">") else token for token in forma)


def _concreto(forma) -> list[str]:
    argv = []
    for token in forma:
        if token.startswith("<") and token.endswith(">"):
            if token not in VALORES:
                raise AssertionError(f"hueco sin valor concreto en la tabla: {token}")
            argv.append(VALORES[token])
        else:
            argv.append(token)
    return argv


def _casos_switch(texto: str, desde: str, hasta: str) -> dict[str, bool]:
    """Casos `case .x: return true|false` de un interruptor de `OrdenBackend`."""
    cuerpo = texto.split(desde, 1)[1].split(hasta, 1)[0]
    valores = {}
    for coincidencia in re.finditer(r"case\s+([^:]+?):\s*return\s+(true|false)", cuerpo, re.S):
        for nombre in re.findall(r"\.(\w+)", coincidencia.group(1)):
            valores[nombre] = coincidencia.group(2) == "true"
    return valores


def _variantes_swift(ruta: Path):
    """Formas que emite la app, con los valores variables normalizados a <v>."""
    for nombre, variantes in guarda._plantillas_de_ordenes(ruta):
        caso = "ajuste" if nombre.startswith("argumentosAjuste ") else re.match(r"\.(\w+)", nombre).group(1)
        for variante in variantes:
            yield caso, tuple(valor if tipo == "lit" else "<v>" for tipo, valor in variante)


def _contrato_esperado(caso: str, forma: tuple[str, ...], stdin: dict[str, bool],
                       comun: dict[str, bool]) -> str:
    if forma[-1] == "--json-stdin":
        return "json-stdin"
    if stdin.get(caso):
        return "json+stdin"
    if comun.get(caso) is False:
        return "texto" if forma[0] in ("cancelar-descarga", "red-local") else "json-directo"
    return "json"


def _derivas(tabla, ruta: Path) -> list[str]:
    """Inconsistencias entre una tabla canónica y la tabla Swift productora."""
    texto = guarda._leer_ordenes(ruta)
    stdin = _casos_switch(texto, "public var usaStdinJSON: Bool {", "public var usaContratoComun")
    comun = _casos_switch(texto, "public var usaContratoComun: Bool {", "public var limiteStdin")
    canonicas, derivas = {}, []
    for forma, contrato in tabla:
        if contrato not in CONTRATOS:
            derivas.append(f"contrato desconocido en «{' '.join(forma)}»: {contrato}")
        normal = _normal(forma)
        if normal in canonicas:
            derivas.append(f"forma duplicada en ORDENES_APP: {' '.join(forma)}")
        canonicas[normal] = (forma, contrato)
    if conversion_en_tabla := canonicas.keys() & FORMAS_CONVERSION_MCODE:
        for forma in sorted(conversion_en_tabla):
            derivas.append(f"ORDENES_APP no debe declarar forma de mcode-servidor: {' '.join(forma)}")
    swift = list(_variantes_swift(ruta))
    for caso, forma in swift:
        # La app entrega estas formas al CLI mcode-servidor; no son deriva de
        # la allowlist app↔modelos-control.
        if forma in FORMAS_CONVERSION_MCODE:
            continue
        if forma not in canonicas:
            derivas.append(f"la app emite «{' '.join(forma)}» y no está en ORDENES_APP")
            continue
        esperado = _contrato_esperado(caso, forma, stdin, comun)
        if canonicas[forma][1] != esperado:
            derivas.append(f"contrato de «{' '.join(forma)}»: tabla="
                           f"{canonicas[forma][1]}, app={esperado}")
    emitidas = {forma for _, forma in swift}
    for forma in canonicas:
        if forma not in emitidas:
            derivas.append(f"ORDENES_APP declara «{' '.join(forma)}» y la app no la emite")
    return derivas


def _verbos_de_la_puerta(fuente: str) -> set[str]:
    """Verbos de la tupla de `main()` que decide la rama única de `app_api`."""
    arbol = ast.parse(fuente)
    main = next(n for n in arbol.body
                if isinstance(n, ast.FunctionDef) and n.name == "main")
    tuplas = []
    for nodo in ast.walk(main):
        if not (isinstance(nodo, ast.Compare) and isinstance(nodo.left, ast.Subscript)
                and any(isinstance(op, ast.In) for op in nodo.ops)):
            continue
        for comparador in nodo.comparators:
            if not isinstance(comparador, ast.Tuple) or len(comparador.elts) < 20:
                continue
            if not all(isinstance(e, ast.Constant) and isinstance(e.value, str)
                       for e in comparador.elts):
                continue
            tuplas.append(comparador)
    if len(tuplas) != 1:
        raise AssertionError(f"se esperaba una única tupla de verbos en la puerta; hay {len(tuplas)}")
    return {e.value for e in tuplas[0].elts}


def _derivas_puerta(fuente: str, tabla) -> list[str]:
    """La puerta no mantiene verbos propios: todo lo que acepta sale de ORDENES_APP.

    El sentido tabla → puerta no se comprueba aquí porque la tabla incluye órdenes que sirven
    ramas heredadas de `ordenes_v2` (`uso`, `descargas`, `cuentas`…); ese sentido lo cubre la
    prueba de comportamiento que recorre las 149 formas canónicas completas.
    """
    verbos_tabla = {forma[0] for forma, _ in tabla}
    try:
        verbos_puerta = _verbos_de_la_puerta(fuente)
    except AssertionError as e:
        return [str(e)]
    derivas = []
    if sobrantes := sorted(verbos_puerta - verbos_tabla - VERBOS_HEREDADOS - VERBOS_CLI_SOLO):
        derivas.append(f"la puerta acepta verbos fuera de ORDENES_APP: {sobrantes}")
    if ausentes := sorted(VERBOS_HEREDADOS - verbos_puerta):
        derivas.append(f"la puerta dejó de aceptar verbos heredados de sondas.py: {ausentes}")
    return derivas


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        from gestor_modelos import rutas

        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        sandbox = tempfile.mkdtemp(prefix="gestor-ordenes-", dir=rutas.NVME_PRUEBAS)
        try:
            r = subprocess.run(
                [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_app_ordenes_cli", "-v"],
                cwd=LIB,
                capture_output=True,
                text=True,
                env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"),
            )
        finally:
            shutil.rmtree(sandbox, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-2500:] + r.stderr[-3000:])

        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAllowlistUnica(unittest.TestCase):
    def setUp(self):
        guarda.exigir_aislado()
        self.cli = guarda._cargar_cli(CONTROL)
        self.ruta_swift = guarda._ruta_orden_backend()

    def test_la_tabla_canonica_no_tiene_derivas(self):
        self.assertGreaterEqual(len(self.cli.ORDENES_APP), 140,
                                f"tabla recortada: {len(self.cli.ORDENES_APP)} filas")
        self.assertEqual(_derivas(self.cli.ORDENES_APP, self.ruta_swift), [])

    def test_conversion_va_a_mcode_servidor_y_no_omite_ordenes_inventadas(self):
        esperadas = {
            ("--conversion", "formatos"),
            ("--conversion", "planificar"),
            ("--conversion", "ejecutar"),
            ("--conversion", "estado", "<v>"),
            ("--conversion", "cancelar", "<v>"),
        }
        self.assertEqual(FORMAS_CONVERSION_MCODE, esperadas)
        formas_canonicas = {_normal(forma) for forma, _ in self.cli.ORDENES_APP}
        self.assertFalse(formas_canonicas & FORMAS_CONVERSION_MCODE,
                         "ORDENES_APP no debe contener órdenes dirigidas a mcode-servidor")
        self.assertEqual(_derivas(self.cli.ORDENES_APP, self.ruta_swift), [])

        originales = list(_variantes_swift(self.ruta_swift))
        conversiones = [("conversion", forma) for forma in esperadas]
        with mock.patch(__name__ + "._variantes_swift", return_value=originales + conversiones):
            self.assertEqual(_derivas(self.cli.ORDENES_APP, self.ruta_swift), [])

        formas_no_autorizadas = (
            ("--conversion", "inventada"),
            ("--conversion", "estado"),
        )
        for forma in formas_no_autorizadas:
            with self.subTest(forma=forma):
                with mock.patch(__name__ + "._variantes_swift",
                                return_value=originales + [("conversion", forma)]):
                    derivas = _derivas(self.cli.ORDENES_APP, self.ruta_swift)
                self.assertTrue(any("--conversion" in deriva for deriva in derivas), derivas)

        for forma in esperadas:
            with self.subTest(guarda_compartida=forma):
                tokens = tuple(("var", "valor") if token == "<v>" else ("lit", token)
                               for token in forma)
                with mock.patch.object(guarda, "_plantillas_de_ordenes",
                                       return_value=[("conversion", [tokens])]):
                    self.assertEqual(guarda._verificar_contrato(self.ruta_swift, Path(CONTROL)), [])

        for forma in formas_no_autorizadas:
            with self.subTest(guarda_compartida=forma):
                tokens = tuple(("var", "valor") if token == "<v>" else ("lit", token)
                               for token in forma)
                with mock.patch.object(guarda, "_plantillas_de_ordenes",
                                       return_value=[("conversion", [tokens])]):
                    violaciones = guarda._verificar_contrato(self.ruta_swift, Path(CONTROL))
                self.assertTrue(violaciones, f"la forma no autorizada pasó: {forma}")

    def test_la_guarda_de_d0a_u1_sigue_sin_violaciones(self):
        violaciones = guarda._verificar_contrato(self.ruta_swift, Path(CONTROL))
        self.assertEqual(violaciones, [],
                         "la app emite órdenes que el CLI rechaza:\n" + "\n".join(violaciones))

    def test_cada_forma_canonica_cruza_la_puerta(self):
        with guarda._despacho_simulado(self.cli) as sesion:
            for forma, contrato in self.cli.ORDENES_APP:
                with self.subTest(forma=" ".join(forma), contrato=contrato):
                    rechazo = sesion.probar(_concreto(forma), Path(CONTROL))
                    self.assertIsNone(rechazo, f"{' '.join(forma)} → {rechazo}")

    def test_las_ordenes_de_operador_son_de_terminal(self):
        tabla = {forma for forma, _ in self.cli.ORDENES_APP}
        emitidas = {forma for _, forma in _variantes_swift(self.ruta_swift)}
        for forma, rechazo in ORDENES_OPERADOR.items():
            with self.subTest(forma=" ".join(forma)):
                self.assertNotIn(forma, tabla, "una orden de operador no es una orden de la app")
                self.assertNotIn(forma, emitidas, "la app no puede firmar como operador")
                self.assertIn(f"\n  modelos-control {' '.join(forma)} ", self.cli.AYUDA_V2)
                r = subprocess.run([sys.executable, CONTROL, *forma], input="{}",
                                   capture_output=True, text=True, timeout=120,
                                   env={**os.environ, "GESTOR_LIB": LIB})
                self.assertEqual(r.returncode, 1, r.stdout[:500] + r.stderr[-1000:])
                self.assertEqual(json.loads(r.stdout)["error"], {"codigo": "entrada", "mensaje": rechazo})

    def test_la_ayuda_de_main_publica_la_tabla(self):
        with mock.patch.object(sys, "argv", [CONTROL, "--help"]):
            salida = io.StringIO()
            with mock.patch.object(sys, "stdout", salida):
                codigo = self.cli.main()
        self.assertEqual(codigo, 0)
        texto = salida.getvalue()
        # La constante congelada que publica main() es exactamente la generada de la tabla: una
        # copia mantenida a mano, aunque conserve todas las formas, no pasa.
        esperado = self.cli.ayuda_ordenes_app(self.cli.ORDENES_APP)
        self.assertEqual(self.cli.AYUDA_ORDENES_APP, esperado)
        self.assertTrue(texto.endswith(esperado + "\n"),
                        "la ayuda no termina en el bloque generado de ORDENES_APP")
        lineas = texto.splitlines()
        cabecera = "Órdenes de la app (allowlist única; generada de ORDENES_APP):"
        self.assertEqual(lineas[lineas.index(cabecera):], esperado.splitlines()[1:],
                         "el bloque de ayuda tiene formas que no salen de ORDENES_APP")

    def test_la_puerta_se_valida_en_los_dos_sentidos(self):
        fuente = guarda._leer_ordenes(Path(CONTROL))
        self.assertEqual(_derivas_puerta(fuente, self.cli.ORDENES_APP), [])
        # Mutaciones que demuestran que la comprobación no es vacía: un verbo inventado en la
        # puerta (segunda lista) y la retirada de un verbo heredado que sigue documentado.
        sobrante = fuente.replace('"estado-app", "explorar",',
                                  '"orden-inventada", "estado-app", "explorar",', 1)
        self.assertNotEqual(sobrante, fuente)
        self.assertIn("orden-inventada", _derivas_puerta(sobrante, self.cli.ORDENES_APP)[0])
        sin_heredado = fuente.replace('"sondear", "playground",', '"playground",', 1)
        self.assertNotEqual(sin_heredado, fuente)
        self.assertIn("sondear", _derivas_puerta(sin_heredado, self.cli.ORDENES_APP)[0])

    def test_una_orden_inventada_no_llega_a_app_api(self):
        from gestor_modelos import app_api

        with guarda._despacho_simulado(self.cli) as sesion:
            with mock.patch.object(app_api, "despachar",
                                   side_effect=guarda._Aceptada("despachar")):
                rechazo = sesion.probar(["orden-inventada", "--json"], Path(CONTROL))
        self.assertEqual(rechazo, "la puerta responde con la ayuda (salida 2)",
                         "la puerta despachó a app_api una orden que no está en ORDENES_APP")

    def test_la_ayuda_se_genera_de_la_tabla_y_no_de_una_copia(self):
        mutada = tuple(r for r in self.cli.ORDENES_APP
                       if r[0] != ("estado-app", "--json")) + (
            (("orden-inventada", "--json"), "json"),
        )
        ayuda = self.cli.ayuda_ordenes_app(mutada)
        self.assertNotIn("modelos-control estado-app --json", ayuda)
        self.assertIn("modelos-control orden-inventada --json", ayuda)

    def test_cualquier_deriva_en_la_tabla_falla(self):
        base = list(self.cli.ORDENES_APP)
        mutaciones = {
            "quitar una forma": [r for r in base if r[0] != ("estado-app", "--json")],
            "cambiar un verbo": [
                (("magnitude-preflight", "<id>", "--yaml"), c)
                if forma == ("magnitude-preflight", "<id>", "--json") else (forma, c)
                for forma, c in base
            ],
            "cambiar un contrato": [
                (forma, "json-directo") if forma == ("estado-app", "--json") else (forma, c)
                for forma, c in base
            ],
            "añadir una forma que la app no emite": base + [(("orden-inventada", "--json"), "json")],
        }
        for nombre, mutada in mutaciones.items():
            with self.subTest(deriva=nombre):
                self.assertNotEqual(_derivas(tuple(mutada), self.ruta_swift), [], nombre)

    def test_raices_solo_admite_la_forma_sin_tilde(self):
        from gestor_modelos import app_api

        mala = app_api.despachar(["artefactos", "raíces", "listar", "--json"])
        self.assertEqual(mala["error"]["codigo"], "entrada")

    def test_cuatro_ordenes_app_llegan_a_sus_manejadores_reales(self):
        import json
        from gestor_modelos import app_api, autopiloto, descripcion_imagen, documentos, grafo

        casos = (
            ("imagen", descripcion_imagen, "despachar",
             ["describir-imagen", "no-existe.png", "--json"], None),
            ("documentos", documentos, "pasada_vigilancia",
             ["documentos", "vigilar", "id-invalido!", "--json"], None),
            ("autopiloto", autopiloto, "reintentar",
             ["autopiloto", "reintentar", "--json-stdin"], "{}"),
            ("grafo", grafo, "consultar",
             ["grafo", "consultar", "--json-stdin"],
             '{"version_contrato":1,"id":"modelo:ausente"}'),
        )
        for nombre, modulo, funcion, argv, entrada in casos:
            with self.subTest(orden=nombre):
                original = getattr(modulo, funcion)
                with mock.patch.object(modulo, funcion, wraps=original) as manejador:
                    resultado = app_api.despachar(argv, io.StringIO(entrada) if entrada is not None else None)
                manejador.assert_called_once()
                serializado = json.dumps(resultado, ensure_ascii=False)
                self.assertIsInstance(json.loads(serializado), dict)
                self.assertIn("estado", resultado)


if __name__ == "__main__":
    unittest.main()
