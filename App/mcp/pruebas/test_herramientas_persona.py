"""Lista de herramientas de la persona del asistente.

La lista llega al servidor por la variable de entorno BRIDA_HERRAMIENTAS_PERSONA (el `env` de
`brida` en el mcp.json de la sesión omp). Sin variable hay catálogo completo; con variable, un
conjunto validado posiblemente vacío. Aquí se prueba la validación, la aplicación en el núcleo
y en una sesión MCP real, y que el catálogo canónico sigue fijado.
"""

import json
import os
import subprocess
import unittest
from pathlib import Path

from brida_mcp.areas import NUCLEO, Areas
from brida_mcp.auditoria import Auditoria
from brida_mcp.confirmaciones import Confirmaciones
from brida_mcp.herramientas import construir_catalogo
from brida_mcp.modelos_control import ModelosControl
from brida_mcp.nucleo import Herramienta, Invocador, Nivel
from brida_mcp.servidor import VARIABLE_HERRAMIENTAS_PERSONA, herramientas_permitidas

from .ayudas import (catalogo_backend, comando_con_clave, directorio_temporal,
                     doble_modelos_control)
from .firma_prueba import nuevo_par

RAIZ_PAQUETE = Path(__file__).resolve().parent.parent

# La lista permitida se valida contra el catálogo canónico del backend, no contra otra lista escrita a mano.
CATALOGO_CANONICO = {op["id"] for op in catalogo_backend()["operaciones"]}

ESQUEMA_VACIO = {"type": "object", "properties": {}, "additionalProperties": False}


class Validacion(unittest.TestCase):
    """herramientas_permitidas: la lista cruda del entorno contra el catálogo conocido."""

    CATALOGO = sorted(CATALOGO_CANONICO)

    def test_sin_variable_devuelve_none(self):
        self.assertIsNone(herramientas_permitidas({}, self.CATALOGO))

    def test_variable_vacia_devuelve_conjunto_vacio(self):
        self.assertEqual(herramientas_permitidas({VARIABLE_HERRAMIENTAS_PERSONA: ""},
                                                 self.CATALOGO), frozenset())

    def test_nombres_conocidos_se_conservan(self):
        self.assertEqual(herramientas_permitidas({VARIABLE_HERRAMIENTAS_PERSONA: "estado,ui_navegar"},
                                                 self.CATALOGO), frozenset({"estado", "ui_navegar"}))

    def test_espacios_duplicados_y_segmentos_vacios_se_normalizan(self):
        bruto = " estado , estado ,, ui_filtrar ,"
        self.assertEqual(herramientas_permitidas({VARIABLE_HERRAMIENTAS_PERSONA: bruto},
                                                 self.CATALOGO), frozenset({"estado", "ui_filtrar"}))

    def test_desconocidas_se_ignoran_con_aviso(self):
        with self.assertLogs("brida_mcp", level="WARNING") as capturado:
            resultado = herramientas_permitidas({VARIABLE_HERRAMIENTAS_PERSONA: "estado,navegar_x"},
                                                 self.CATALOGO)
        self.assertEqual(resultado, frozenset({"estado"}))
        self.assertIn("navegar_x", "\n".join(capturado.output))

    def test_solo_desconocidas_da_conjunto_vacio(self):
        with self.assertLogs("brida_mcp", level="WARNING"):
            self.assertEqual(herramientas_permitidas({VARIABLE_HERRAMIENTAS_PERSONA: "x,y"},
                                                     self.CATALOGO), frozenset())


class Invocacion(unittest.TestCase):
    """El Invocador acota catálogo y llamadas a la lista permitida de la sesión."""

    def setUp(self):
        self._tmp = directorio_temporal()
        self.dir = Path(self._tmp.name)
        self.reloj = [1_000.0]
        self.auditoria = Auditoria(self.dir / "asistente-auditoria.jsonl", ahora=lambda: self.reloj[0])
        secreto, self.publica = nuevo_par()
        self.confirmaciones = Confirmaciones(self.dir / "confirmaciones", self.publica,
                                             ahora=lambda: self.reloj[0])
        self.llamadas: list[str] = []

    def tearDown(self):
        self._tmp.cleanup()

    def herramienta(self, nombre):
        def ejecutar(argumentos):
            self.llamadas.append(nombre)
            return {"ok": True}

        return Herramienta(nombre=nombre, nivel=Nivel.LECTURA, descripcion="prueba",
                           esquema=ESQUEMA_VACIO, ejecutar=ejecutar)

    def invocador(self, permitidas):
        nombres = ("estado", "ui_estado", "ui_navegar")
        return Invocador([self.herramienta(n) for n in nombres], self.confirmaciones, self.auditoria,
                         areas=Areas(dict.fromkeys(nombres, NUCLEO), permitidas))

    def lineas_auditoria(self):
        ruta = self.dir / "asistente-auditoria.jsonl"
        if not ruta.exists():
            return []
        return [json.loads(linea) for linea in ruta.read_text(encoding="utf-8").splitlines()]

    def test_sin_permitidas_el_catalogo_es_completo(self):
        inv = self.invocador(None)
        self.assertEqual([h.nombre for h in inv.catalogo()], ["estado", "ui_estado", "ui_navegar"])

    def test_catalogo_acotado_a_la_lista_conserva_el_orden_del_catalogo(self):
        inv = self.invocador({"ui_navegar", "estado"})
        self.assertEqual([h.nombre for h in inv.catalogo()], ["estado", "ui_navegar"])

    def test_lista_vacia_no_expone_nada(self):
        inv = self.invocador(frozenset())
        self.assertEqual(inv.catalogo(), [])

    def test_llamada_fuera_de_la_lista_se_deniega_y_se_audita(self):
        inv = self.invocador({"estado"})

        resultado = inv.invocar("ui_estado", {})

        self.assertEqual(resultado.estado, "denegada")
        self.assertIn("no incluye esta herramienta", resultado.motivo or "")
        self.assertEqual(self.llamadas, [])
        lineas = self.lineas_auditoria()
        self.assertEqual([linea["estado"] for linea in lineas], ["denegada"])
        self.assertEqual(lineas[0]["herramienta"], "ui_estado")

    def test_llamada_dentro_de_la_lista_ejecuta(self):
        inv = self.invocador({"estado"})

        resultado = inv.invocar("estado", {})

        self.assertEqual(resultado.estado, "ejecutada")
        self.assertEqual(self.llamadas, ["estado"])


class SesionMCP(unittest.TestCase):
    """Una sesión MCP real por subprocess: el filtro llega por el entorno, como en la app."""

    def setUp(self):
        self._tmp = directorio_temporal()
        self.dir = Path(self._tmp.name)
        self.datos = self.dir / "asistente"
        self.registro_mc = self.dir / "registro-mc.jsonl"
        self.binario_mc = doble_modelos_control(self.dir)
        self.secreto, self.publica = nuevo_par()
        # El subproceso importa brida_mcp desde el árbol: sin esto deja __pycache__ en cada pasada.
        self.entorno = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.dir),
            "PYTHONPATH": str(RAIZ_PAQUETE),
            "PYTHONDONTWRITEBYTECODE": "1",
            "BRIDA_ASISTENTE_DIR": str(self.datos),
            "BRIDA_MODELOS_CONTROL": str(self.binario_mc),
            "BRIDA_DOBLE_REGISTRO": str(self.registro_mc),
        }

    def tearDown(self):
        self._tmp.cleanup()

    def sesion(self, *mensajes, herramientas_persona=None):
        entorno = dict(self.entorno)
        if herramientas_persona is not None:
            entorno[VARIABLE_HERRAMIENTAS_PERSONA] = herramientas_persona
        entrada = "".join(json.dumps(m) + "\n" for m in mensajes)
        return subprocess.run(comando_con_clave(self.publica), input=entrada,
                              capture_output=True, text=True, env=entorno,
                              cwd=RAIZ_PAQUETE, timeout=60)

    @staticmethod
    def initialize():
        return {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                           "clientInfo": {"name": "prueba", "version": "0"}}}

    @staticmethod
    def listar(id_=2):
        return {"jsonrpc": "2.0", "id": id_, "method": "tools/list"}

    @staticmethod
    def llamada(nombre, argumentos, id_=3):
        return {"jsonrpc": "2.0", "id": id_, "method": "tools/call",
                "params": {"name": nombre, "arguments": argumentos}}

    @staticmethod
    def respuestas(proceso):
        return [json.loads(linea) for linea in proceso.stdout.splitlines() if linea.strip()]

    @staticmethod
    def nombres_tools(respuesta):
        return {h["name"] for h in respuesta["result"]["tools"]}

    @staticmethod
    def contenido(respuesta):
        return json.loads(respuesta["result"]["content"][0]["text"])

    def test_sin_variable_empieza_por_el_nucleo_y_cualquier_herramienta_se_puede_usar(self):
        proceso = self.sesion(self.initialize(), self.listar(), self.llamada("base_estado", {}))
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        respuestas = self.respuestas(proceso)
        self.assertEqual(self.nombres_tools(respuestas[1]),
                         {op["id"] for op in catalogo_backend()["operaciones"] if op["area"] == NUCLEO})
        self.assertEqual(self.contenido(respuestas[2])["estado"], "ejecutada",
                         "el área ordena lo que se ve, no lo que se permite")

    def test_con_lista_el_catalogo_solo_incluye_las_pedidas(self):
        proceso = self.sesion(self.initialize(), self.listar(),
                              herramientas_persona="estado,ui_navegar")
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        self.assertEqual(self.nombres_tools(self.respuestas(proceso)[1]),
                         {"estado", "ui_navegar"})

    def test_lista_personalizada_puede_incluir_preparar_licencia(self):
        proceso = self.sesion(self.initialize(), self.listar(),
                              herramientas_persona="licencia_preparar")
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        self.assertEqual(self.nombres_tools(self.respuestas(proceso)[1]),
                         {"licencia_preparar"})

    def test_lista_vacia_catalogo_vacio_y_llamada_denegada(self):
        proceso = self.sesion(self.initialize(), self.listar(), self.llamada("estado", {}),
                              herramientas_persona="")
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        respuestas = self.respuestas(proceso)
        self.assertEqual(respuestas[1]["result"]["tools"], [])
        self.assertTrue(respuestas[2]["result"]["isError"])
        self.assertEqual(self.contenido(respuestas[2])["estado"], "denegada")

    def test_llamada_fuera_de_lista_se_deniega_con_motivo(self):
        proceso = self.sesion(self.initialize(), self.listar(), self.llamada("ui_estado", {}),
                              herramientas_persona="estado")
        respuestas = self.respuestas(proceso)
        self.assertTrue(respuestas[2]["result"]["isError"])
        contenido = self.contenido(respuestas[2])
        self.assertEqual(contenido["estado"], "denegada")
        self.assertIn("no incluye esta herramienta", contenido["motivo"])

    def test_llamada_dentro_de_lista_ejecuta(self):
        proceso = self.sesion(self.initialize(), self.listar(), self.llamada("estado", {}),
                              herramientas_persona="estado,ui_navegar")
        respuestas = self.respuestas(proceso)
        self.assertFalse(respuestas[2]["result"]["isError"])
        contenido = self.contenido(respuestas[2])
        self.assertEqual(contenido["estado"], "ejecutada")
        self.assertEqual(contenido["datos"]["total"], 2)

    def test_desconocida_no_rompe_la_sesion_y_se_anota(self):
        proceso = self.sesion(self.initialize(), self.listar(),
                              herramientas_persona="estado,navegar_fantasma")
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        self.assertEqual(self.nombres_tools(self.respuestas(proceso)[1]), {"estado"})
        self.assertIn("navegar_fantasma", proceso.stderr)


class Canonico(unittest.TestCase):
    def test_el_catalogo_sigue_fijando_la_lista_canonica(self):
        with directorio_temporal() as tmp:
            doble = doble_modelos_control(Path(tmp))
            entorno = {"BRIDA_DOBLE_REGISTRO": str(Path(tmp) / "registro.jsonl")}
            nombres = {h.nombre for h in construir_catalogo(
                ModelosControl(str(doble), entorno_padre=entorno), lambda url: None)}
        self.assertEqual(nombres, CATALOGO_CANONICO)


if __name__ == "__main__":
    unittest.main()
