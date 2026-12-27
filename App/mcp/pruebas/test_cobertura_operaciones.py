"""Cobertura §6.1: el catálogo del backend, las herramientas del Asistente y las órdenes del CLI.

Falla si alguna operación no está en los sitios que le tocan: toda operación del catálogo es
una herramienta del Asistente, y toda operación del backend tiene una orden del CLI que existe
de verdad. Las operaciones de la interfaz (dueño `app.*`) las ejecuta la propia app; no tienen
orden del CLI y su prueba de superficie vive en Swift.
"""

import ast
import os
import re
import sys
import unittest
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[3]
BACKEND = RAIZ / "backend"
if str(BACKEND) not in sys.path:
    sys.path.insert(0, str(BACKEND))

from gestor_modelos import catalogo_operaciones as co   # noqa: E402
from gestor_modelos.catalogo import cobertura   # noqa: E402

from brida_mcp.herramientas import construir_catalogo   # noqa: E402
from brida_mcp.modelos_control import ModelosControl, Preparado    # noqa: E402
from .ayudas import (directorio_temporal, doble_modelos_control, leer_registro,
                     nombres_reflejo_swift)
from .peticiones import PETICIONES

RUTA_CLI = BACKEND / "bin" / "modelos-control"
ORDENES_APP_SWIFT = BACKEND.parent / "App/Sources/GestorModelos/OrdenesApp/OrdenesApp.swift"
RUTA_CONVERSION = BACKEND / "gestor_modelos" / "conversion_modelos.py"


def _verbos_despachados(fonte: str) -> set[str]:
    """Los verbos que `main()` despacha: `a[0] == "x"` y `a[0] in (...)`."""
    arbol = ast.parse(fonte)
    verbos: set[str] = set()
    for nodo in ast.walk(arbol):
        if not isinstance(nodo, ast.Compare):
            continue
        izquierdo = nodo.left
        if not (isinstance(izquierdo, ast.Subscript)
                and isinstance(izquierdo.slice, ast.Constant)
                and izquierdo.slice.value == 0):
            continue
        for operador, comparador in zip(nodo.ops, nodo.comparators):
            if isinstance(operador, ast.Eq) and isinstance(comparador, ast.Constant) \
                    and isinstance(comparador.value, str):
                verbos.add(comparador.value)
            elif isinstance(operador, ast.In) and isinstance(comparador, (ast.Tuple, ast.List)):
                for elemento in comparador.elts:
                    if isinstance(elemento, ast.Constant) and isinstance(elemento.value, str):
                        verbos.add(elemento.value)
    return verbos


def _ordenes_app(fonte: str) -> tuple[tuple[str, ...], ...]:
    """Lee las formas de argv desde la allowlist canónica del CLI."""
    arbol = ast.parse(fonte)
    for nodo in ast.walk(arbol):
        if not isinstance(nodo, ast.Assign):
            continue
        if not any(isinstance(destino, ast.Name) and destino.id == "ORDENES_APP_TEXTO"
                   for destino in nodo.targets):
            continue
        texto = ast.literal_eval(nodo.value)
        return tuple(tuple(linea.split(" | ", 1)[0].split())
                     for linea in texto.splitlines() if linea.strip())
    raise AssertionError("el CLI no declara ORDENES_APP_TEXTO")


# Las admite el CLI, pero la app no las lanza: su botón repara directamente y carga con el contexto guardado.
SOLO_DIAGNOSTICO = ("reparar-rutas", "--solo-diagnostico", "--json")
CON_CONTEXTO = {("modelo", accion, "<v>", "--contexto", "<v>", forma)
                for accion in ("cargar", "reiniciar") for forma in ("--json", "--json-stdin")}

# Órdenes que solo usa el Asistente: la app elige y propone en su propia pantalla.
SOLO_ASISTENTE = {("generar", que, "--json-stdin") for que in ("proponer", "entradas")} | {
    ("x-guardados", "consultar", "--json-stdin"), ("x-guardados", "categoria", "--json-stdin"), ("x-guardados", "anotar", "--json-stdin"),
    ("x-leer", "--json-stdin"),
    ("descargas", "--con-restos")}
# Las que lanza la barra de menús y no la app, con la forma en que las escribe la ayuda del CLI.
DE_LA_BARRA = {
    ("cerrar", "<v>"): "cerrar <pid>", ("liberar", "--todos"): "liberar --todos", ("ignorar", "<v>"): "ignorar <repo>",
    ("sincronizar",): "sincronizar", ("actualizar-motores",): "actualizar-motores",
    ("imagen", "cargar", "<v>"): "imagen cargar|descargar <id>",
    ("imagen", "descargar", "<v>"): "imagen cargar|descargar <id>"}


def _ordenes_sin_ventana(fuente: str) -> set[tuple[str, ...]]:
    """Las que atiende la propia app: cada `case ["harness", "ver", "--json"]` de `OrdenesApp.responder`."""
    return {tuple(re.findall(r'"([^"]+)"', lista)) for lista in re.findall(r"case \[([^\]]+)\]:", fuente)}


def _acepta(admitida: tuple[str, ...], forma: tuple[str, ...]) -> bool:
    """Un hueco de la forma admitida vale para cualquier valor, fijo o por rellenar."""
    return len(admitida) == len(forma) and all(a in ("<v>", f) for a, f in zip(admitida, forma))


def _opciones_revisar(fonte: str) -> set[str]:
    """Opciones reconocidas por el validador real del CLI."""
    arbol = ast.parse(fonte)
    for nodo in ast.walk(arbol):
        if (isinstance(nodo, ast.Call) and isinstance(nodo.func, ast.Name)
                and nodo.func.id == "revisar" and len(nodo.args) >= 4
                and isinstance(nodo.args[3], ast.Set)):
            return {elemento.value for elemento in nodo.args[3].elts
                    if isinstance(elemento, ast.Constant) and isinstance(elemento.value, str)}
    raise AssertionError("el CLI no declara el conjunto de opciones revisadas")


class CoberturaOperaciones(unittest.TestCase):
    def setUp(self):
        self.herramientas = construir_catalogo(ModelosControl("modelos-control"), lambda _url: None,
                                               catalogo=co.catalogo_a_json())

    def test_catalogo_y_herramientas_del_asistente_cruzan_en_los_dos_sentidos(self):
        self.assertEqual({op.id for op in co.CATALOGO}, {h.nombre for h in self.herramientas})

    def test_catalogo_mcp_y_reflejo_swift_coinciden_en_los_dos_sentidos(self):
        backend = {op.id for op in co.CATALOGO}
        mcp = {herramienta.nombre for herramienta in self.herramientas}
        swift = nombres_reflejo_swift()
        self.assertEqual(mcp, backend)
        self.assertEqual(len(swift), len(set(swift)), "Swift repite nombres de herramienta")
        self.assertEqual(set(swift), backend)

    def test_toda_operacion_del_backend_tiene_una_orden_cli_que_existe(self):
        fuente_cli = RUTA_CLI.read_text(encoding="utf-8")
        verbos_cli = _verbos_despachados(fuente_cli)
        ordenes_app = {cobertura.normal(forma) for forma in _ordenes_app(fuente_cli)} | {SOLO_DIAGNOSTICO} | CON_CONTEXTO \
            | SOLO_ASISTENTE | set(DE_LA_BARRA)
        for ayuda in DE_LA_BARRA.values():
            self.assertIn(f"modelos-control {ayuda}", fuente_cli)
        for forma in {SOLO_DIAGNOSTICO} | SOLO_ASISTENTE:
            self.assertIn(" ".join(("modelos-control", *forma)), fuente_cli)
        opciones_cli = _opciones_revisar(fuente_cli)
        conversion = RUTA_CONVERSION.read_text(encoding="utf-8")
        sin_ventana = _ordenes_sin_ventana(ORDENES_APP_SWIFT.read_text(encoding="utf-8"))
        for operacion in co.CATALOGO:
            if not operacion.propietario.startswith("backend."):
                continue
            with self.subTest(operacion=operacion.id):
                self.assertIsNotNone(operacion.orden_cli)
                binario, *resto = operacion.orden_cli
                if binario == "modelos-control":
                    if resto[:1] == ["recomendaciones"] and "--refrescar" in resto:
                        self.assertEqual(resto, ["recomendaciones", "--refrescar"],
                                         f"orden inesperada para {operacion.id}")
                        self.assertIn(resto[0], verbos_cli)
                        self.assertIn("--refrescar", opciones_cli)
                    else:
                        for forma in operacion.formas():
                            self.assertTrue(any(_acepta(admitida, forma[1:]) for admitida in ordenes_app),
                                            f"ORDENES_APP no acepta la orden de {operacion.id}: {forma}")
                elif binario == "mcode-servidor":
                    for forma in operacion.formas():
                        self.assertEqual(forma[1], "--conversion")
                        self.assertRegex(conversion, rf'accion (==|in) .*"{forma[2]}"',
                                         f"mcode-servidor no acepta la orden de {operacion.id}")
                elif binario == "brida-app":
                    self.assertTrue(os.access(BACKEND / "bin" / binario, os.X_OK))
                    self.assertLessEqual({tuple(forma[1:]) for forma in operacion.formas()}, sin_ventana)
                else:
                    self.fail(f"{operacion.id}: orden_cli apunta a «{binario}», un binario desconocido")

    def test_solo_las_operaciones_del_backend_tienen_orden_cli(self):
        for operacion in co.CATALOGO:
            with self.subTest(operacion=operacion.id):
                es_backend = operacion.propietario.startswith("backend.")
                self.assertEqual(bool(operacion.orden_cli), es_backend)

    def test_toda_operacion_tiene_un_dueno_tipado(self):
        for operacion in co.CATALOGO:
            with self.subTest(operacion=operacion.id):
                self.assertTrue(operacion.propietario.startswith(("backend.", "app.")),
                                f"dueño no tipado: «{operacion.propietario}»")

    def test_el_mcp_emite_la_orden_del_catalogo(self):
        # Cada herramienta ejecuta la orden del catálogo (orden_cli[1:]) y añade sus extras
        # detrás. La última llamada registrada debe empezar por la orden declarada.
        with directorio_temporal() as tmp:
            raiz = Path(tmp)
            doble = doble_modelos_control(raiz)
            registro = raiz / "registro.jsonl"
            mc = ModelosControl(str(doble), entorno_padre={"BRIDA_DOBLE_REGISTRO": str(registro),
                                                          "BRIDA_DOBLE_MODO": "todas"})
            herramientas = {h.nombre: h for h in
                            construir_catalogo(mc, lambda _url: None, catalogo=co.catalogo_a_json())}
            for operacion in co.CATALOGO:
                orden = operacion.orden_cli
                if not orden or orden[0] != "modelos-control":
                    continue
                with self.subTest(operacion=operacion.id):
                    argumentos = PETICIONES[operacion.id].argumentos
                    # Lo que toma de su preparación da igual aquí: la fase se comprueba en test_dos_fases.
                    preparado = [Preparado({}, {}, {"plan_id": "p-1", "plan": "p-1"}, "h", None)] * (
                        operacion.ejecucion is not None and operacion.ejecucion.preparar is not None)
                    herramientas[operacion.id].ejecutar(argumentos, *preparado)
                    llamada = leer_registro(registro)[-1]["argv"]
                    self.assertEqual(llamada[:len(orden) - 1], list(orden[1:]),
                                     f"{operacion.id}: la orden emitida no empieza por la del catálogo")


if __name__ == "__main__":
    unittest.main()
