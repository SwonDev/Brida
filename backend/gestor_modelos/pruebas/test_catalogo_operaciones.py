"""El catálogo de operaciones del backend (VISION §6.1).

El catálogo canónico vive en `gestor_modelos.catalogo_operaciones` y es la única fuente de
verdad. Esta prueba comprueba su contrato (fallo cerrado), su forma publicada y la orden de
solo lectura que lo expone `modelos-control operaciones --json`. La cobertura — el cruce del
catálogo con las herramientas del Asistente y con las órdenes del CLI — vive en
`App/mcp/pruebas/test_cobertura_operaciones.py`, donde conviven los tres sitios.
"""
from __future__ import annotations

import io
import importlib.machinery
import importlib.util
import json
import os
import sys
import tempfile
import unittest
from dataclasses import replace
from pathlib import Path
from unittest import mock

LIB = Path(__file__).resolve().parents[2]
if str(LIB) not in sys.path:
    sys.path.insert(0, str(LIB))

from gestor_modelos import catalogo_operaciones as co   # noqa: E402
from gestor_modelos.catalogo import interfaz   # noqa: E402
from gestor_modelos.catalogo.contrato import objeto, segun, textos   # noqa: E402
from gestor_modelos.limites_entrenamiento import LIMITES, PREDETERMINADOS   # noqa: E402

RUTA_CLI = LIB / "bin" / "modelos-control"
CLAVES_CONTRATO = {"id", "version", "description", "titles", "inputSchema", "outputSchema", "errors", "risk",
                   "progress", "reversibility", "owner"}


def exigir_aislado(caso: unittest.TestCase):
    """Cada prueba crea su GESTOR_PRUEBA bajo BRIDA_TMP, que la suite valida como temporal."""
    raiz = os.environ.get("BRIDA_TMP")
    if not raiz or not Path(raiz).is_dir():
        raise AssertionError("prueba sin BRIDA_TMP temporal: no se ejecuta estado real")
    temporal = tempfile.TemporaryDirectory(prefix="catalogo-operaciones-", dir=raiz)
    caso.addCleanup(temporal.cleanup)
    entorno = mock.patch.dict(os.environ, {"BRIDA_AISLADO": "1", "GESTOR_PRUEBA": temporal.name})
    entorno.start()
    caso.addCleanup(entorno.stop)


def cargar_cli(ruta: Path):
    cargador = importlib.machinery.SourceFileLoader("modelos_control_prueba", str(ruta))
    spec = importlib.util.spec_from_loader(cargador.name, cargador)
    modulo = importlib.util.module_from_spec(spec)
    cargador.exec_module(modulo)
    return modulo


class TestContrato(unittest.TestCase):
    def setUp(self):
        exigir_aislado(self)

    def test_el_catalogo_declara_contrato_completo_por_operacion(self):
        self.assertGreaterEqual(len(co.CATALOGO), 17)
        for op in co.CATALOGO:
            with self.subTest(operacion=op.id):
                self.assertGreaterEqual(op.version, 1)
                self.assertTrue(op.errores)
                self.assertTrue(all(error for error in op.errores))
                self.assertTrue(op.propietario.strip())
                self.assertIs(op.entrada.get("additionalProperties"), False)
                self.assertIs(op.salida.get("additionalProperties"), False)
                self.assertIn(op.riesgo, co.RIESGOS)
                self.assertIn(op.progreso, co.PROGRESOS)
                self.assertIn(op.reversibilidad, co.REVERSIBILIDADES)
                es_backend = op.propietario.startswith("backend.")
                self.assertEqual(bool(op.orden_cli), es_backend,
                                 "solo las operaciones del backend declaran orden del CLI")

    def test_catalogo_a_json_publica_la_forma_de_contrato(self):
        datos = co.catalogo_a_json()
        self.assertEqual(datos["version_contrato"], co.VERSION_CONTRATO)
        self.assertEqual(len(datos["operaciones"]), len(co.CATALOGO))
        for operacion in datos["operaciones"]:
            with self.subTest(operacion=operacion["id"]):
                self.assertTrue(CLAVES_CONTRATO <= set(operacion))
                es_backend = operacion["owner"].startswith("backend.")
                self.assertEqual("orden_cli" in operacion, es_backend)
        superficie = datos["superficie_ui"]
        self.assertEqual(set(superficie), {"secciones", "alias", "pestanas", "filtrables", "comandos"})
        self.assertEqual(superficie["secciones"], co.SECCIONES)
        self.assertEqual(superficie["alias"], co.ALIAS_SECCIONES)
        self.assertEqual(superficie["secciones"]["hf"], "Hugging Face")
        self.assertEqual(superficie["alias"]["Explorador HF"], "hf")
        navegar = next(op for op in datos["operaciones"] if op["id"] == "ui_navegar")
        enum_seccion = navegar["inputSchema"]["properties"]["seccion"]["enum"]
        self.assertEqual(enum_seccion, list(co.SECCIONES), "el modelo y la firma hablan de ids, no de nombres")
        self.assertLessEqual(set(superficie["alias"].values()), set(co.SECCIONES))
        self.assertEqual(superficie["comandos"], co.COMANDOS_UI)
        self.assertEqual(superficie["filtrables"], sorted(co.SECCIONES_FILTRABLES))
        self.assertEqual(set(superficie["pestanas"]), set(co.PESTANAS_UI))

    def test_lo_que_lee_la_app_se_genera_de_este_catalogo(self):
        ruta = LIB.parent / "App/scripts/generar-catalogo-operaciones.py"
        spec = importlib.util.spec_from_file_location("generar_catalogo_operaciones", ruta)
        generador = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(generador)
        generados = generador.contenidos()
        self.assertEqual(len(generados), 2)
        for archivo, texto in generados.items():
            with self.subTest(archivo=archivo.name):
                self.assertEqual(archivo.read_text(encoding="utf-8"), texto,
                                 "ejecuta App/scripts/generar-catalogo-operaciones.py")

    def test_operacion_rota_falla_cerrado(self):
        estado = next(op for op in co.CATALOGO if op.id == "estado")
        ui = next(op for op in co.CATALOGO if op.id == "ui_estado")
        # El contrato falla en el constructor: cada caso construye y valida dentro del bloqueo.
        casos = (
            ("dueño", lambda: co.validar_catalogo([replace(estado, propietario="")])),
            ("versión no válida", lambda: co.validar_catalogo([replace(estado, version=0)])),
            ("versión no válida", lambda: co.validar_catalogo([replace(estado, version=True)])),
            ("esquema de entrada", lambda: co.validar_catalogo([replace(estado, entrada={
                "type": "object", "properties": {}, "additionalProperties": True})])),
            ("shell ni argv", lambda: co.validar_catalogo([replace(estado, entrada={
                "type": "object", "properties": {"argv": {"type": "array"}},
                "additionalProperties": False})])),
            ("riesgo no tipado", lambda: co.validar_catalogo([replace(estado, riesgo="peligroso")])),
            ("progreso no tipado", lambda: co.validar_catalogo([replace(estado, progreso="nunca")])),
            ("reversibilidad no tipada", lambda: co.validar_catalogo([replace(estado, reversibilidad="quizas")])),
            ("al menos un error tipado", lambda: co.validar_catalogo([replace(estado, errores=())])),
            ("falta el esquema de salida", lambda: co.validar_catalogo([replace(estado, salida={"type": "array"})])),
            ("su orden del CLI", lambda: co.validar_catalogo([replace(estado, orden_cli=None)])),
            ("no tiene orden del CLI", lambda: co.validar_catalogo([
                replace(ui, orden_cli=("modelos-control", "estado"))])),
            ("id estable", lambda: co.validar_catalogo([replace(estado, id="")])),
        )
        for motivo, construir in casos:
            with self.subTest(motivo=motivo):
                with self.assertRaisesRegex(ValueError, motivo):
                    construir()

    def test_base_estado_conserva_el_contrato_de_lectura_del_lote_14(self):
        base = next(op for op in co.CATALOGO if op.id == "base_estado")
        self.assertEqual(base.propietario, "backend.base")
        self.assertEqual(base.riesgo, "lectura")
        self.assertEqual(base.progreso, "inmediato")
        self.assertEqual(base.reversibilidad, "si")
        self.assertEqual(set(base.entrada["properties"]), {"filtro", "desde"})
        self.assertEqual(base.entrada["required"], [])
        self.assertEqual(base.formas(), {("modelos-control", "base", "estado", "--json")})
        self.assertIs(base.salida["additionalProperties"], False)

    def test_ids_duplicados_fallan_cerrado(self):
        estado = next(op for op in co.CATALOGO if op.id == "estado")
        with self.assertRaisesRegex(ValueError, "duplicado"):
            co.validar_catalogo([estado, estado])

    def test_entrenamiento_lora_publica_contratos_y_limites_fijados(self):
        por_id = {op.id: op for op in co.CATALOGO}
        nombres = {
            "entrenamiento_lora", "entrenamiento_lora_planificar", "entrenamiento_lora_lanzar",
            "entrenamiento_lora_pausar", "entrenamiento_lora_reanudar", "entrenamiento_lora_cancelar",
        }
        self.assertTrue(nombres <= por_id.keys())
        for nombre in nombres:
            self.assertEqual(por_id[nombre].propietario, "backend.entrenamiento_lora")
            self.assertIsNotNone(por_id[nombre].orden_cli)
        self.assertEqual(por_id["entrenamiento_lora"].riesgo, "lectura")
        self.assertEqual(por_id["entrenamiento_lora"].entrada, co.ESQUEMA_VACIO)
        entrada = por_id["entrenamiento_lora_lanzar"].entrada
        self.assertEqual(entrada["properties"]["receta"]["maxLength"], 64)
        self.assertEqual(entrada["properties"]["carpeta"]["maxLength"], 512)
        for nombre in ("steps", "epochs"):
            spec = entrada["properties"][nombre]
            self.assertEqual((spec["minimum"], spec["maximum"]), LIMITES[nombre])
            self.assertEqual(spec["default"], PREDETERMINADOS[nombre])
        trabajo = por_id["entrenamiento_lora_pausar"].entrada["properties"]["trabajo_id"]
        self.assertEqual(trabajo["maxLength"], 64)
        self.assertEqual(trabajo["pattern"], "^[a-z0-9][a-z0-9._-]{0,63}$")

    def test_preparar_licencia_publica_entrada_cerrada_y_orden_real(self):
        licencia = next(op for op in co.CATALOGO if op.id == "licencia_preparar")
        self.assertEqual(licencia.propietario, "backend.navegador_licencias")
        self.assertEqual(licencia.orden_cli,
                         ("modelos-control", "navegador-licencias", "abrir"))
        self.assertEqual(licencia.entrada["properties"]["proveedor"]["enum"],
                         ["huggingface", "civitai"])
        recurso = licencia.entrada["properties"]["recurso"]
        self.assertEqual(recurso["maxLength"], 193)
        for valor in ("autor/modelo-1.0", "123456"):
            self.assertRegex(valor, recurso["pattern"])
        for valor in ("autor", "autor/modelo/otro", "autor/modelo?token=x", "https://sitio.example/a", "-a/b", "0"):
            self.assertNotRegex(valor, recurso["pattern"])
        self.assertIs(licencia.entrada["additionalProperties"], False)


def _operacion(id_: str):
    return next(op for op in co.CATALOGO if op.id == id_)


class TestAprobaciones(unittest.TestCase):
    """Solo espera a la persona lo que destruye, sale del Mac, cuesta dinero o actúa en otra app."""

    def setUp(self):
        exigir_aislado(self)

    def test_en_chino_se_trata_de_tu_y_solo_se_desinstala_un_motor(self):
        for op in co.CATALOGO:
            textos = [op.titulos["zh-Hans"], *([op.aprobacion.efecto["zh-Hans"]] if op.aprobacion else [])]
            with self.subTest(operacion=op.id):
                self.assertNotIn("您", "".join(textos))
                if "motor" not in op.id:
                    self.assertNotIn("卸载", "".join(textos), "sacar de la memoria es 移出内存")

    def test_solo_pide_aprobacion_lo_que_sale_del_mac_o_se_pierde(self):
        por_motivo = {}
        for op in co.CATALOGO:
            if op.aprobacion and not op.aprobacion.tras_privado:
                por_motivo.setdefault(op.aprobacion.motivo, set()).add(op.id)
        self.assertEqual(por_motivo, {
            "sale_del_mac": {
                "modelo_descargar", "modelo_actualizar", "modelo_mejora_descargar", "motor_instalar", "motor_integrar",
                "componente_actualizar", "aceleracion_cambiar", "reparar_rutas", "entrenamiento_lora_lanzar",
                "descargas_servidor", "descargas_directas", "descargas_cuenta", "generacion_componentes",
                "coleccion_crear_de_web", "autopiloto_instalar", "autopiloto_reparar",
                "actualizacion_automatica_cambiar", "componente_automatico", "motores_integrar_solos",
                "pack_descargar", "flujo_descargar", "problema_descargar", "herramienta_instalar",
                "motores_actualizar", "internet_buscar", "internet_leer"},
            "destruye": {"puesta_en_marcha_parar", "modelo_version_borrar", "modelo_borrar", "motor_retirar", "motor_desinstalar", "motor_decision_quitar",
                         "entrenamiento_lora_cancelar",
                         "modelo_instrucciones", "limpieza_hacer", "galeria_borrar", "generacion_descartar",
                         "coleccion_borrar", "indice_borrar", "harness_desconectar", "personal_favorito",
                         "personal_alias", "personal_proyecto", "personal_proyecto_contenido", "personal_estilo",
                         "personal_glosario", "personal_prompt", "personal_recuerdo"},
            "consentimiento": {"modelo_restaurar", "voz_clonar", "voz_convertir", "haru_encender", "modo_seguro_activar",
                               "red_local_cambiar", "personal_recordar", "descarga_cancelar", "trabajar_preparar"},
            "actua_en_otra_app": {"mac_abrir", "mac_actuar_con_permiso", "harness_conectar", "harness_modelo",
                                  "proceso_cerrar", "memoria_vaciar", "modelo_cargar", "modelo_liberar", "modelo_reiniciar", "servidor_cambiar",
                                  "servidor_version", "servidor_auto"},
        })
        # Estas solo preguntan si le quitan algo a alguien (apagan otro modelo o cortan respuestas) o si hay que salir.
        self.assertEqual({op.id: op.aprobacion.solo_con for op in co.CATALOGO if op.aprobacion and op.aprobacion.solo_con},
                         {"modelo_cargar": "se_apaga", "modelo_liberar": "pierde", "modelo_reiniciar": "pierde",
                          "internet_leer": "sale_a",
                          "servidor_cambiar": "en_vuelo",
                          "servidor_version": "en_vuelo", "servidor_auto": "en_vuelo"})
        # Buscar fuera solo pregunta si el Asistente acaba de leer algo privado.
        self.assertEqual({op.id for op in co.CATALOGO if op.aprobacion and op.aprobacion.tras_privado},
                         {"modelos_buscar", "modelo_cabe", "modelo_ficha", "descarga_planear", "licencia_preparar", "ui_filtrar", "x_leer"})
        self.assertEqual(_operacion("reparar_rutas").aprobacion.salvo, {"solo_diagnostico": (True,)})

    def test_de_lo_que_guarda_la_persona_solo_anadir_no_pregunta(self):
        libres = {op.id: op.aprobacion.salvo.get("accion", ()) for op in co.CATALOGO
                  if op.area == "personal" and op.aprobacion}
        self.assertEqual(libres, {
            "personal_favorito": ("anadir", "crear_coleccion"), "personal_alias": (),
            "personal_proyecto": ("crear", "duplicar", "guardar_plantilla"),
            "personal_proyecto_contenido": ("anadir_receta", "anadir_resultado", "anadir_documentos"),
            "personal_estilo": ("crear",), "personal_glosario": ("anadir",), "personal_prompt": ("guardar",),
            "personal_recordar": (), "personal_recuerdo": ()})

    def test_lo_destructivo_no_carga_sin_aprobacion_ni_lo_reversible_la_pide_de_mas(self):
        cancelar, lanzar = _operacion("entrenamiento_lora_cancelar"), _operacion("entrenamiento_lora_lanzar")
        casos = (
            ("pide aprobación", lambda: replace(cancelar, aprobacion=None)),
            ("no pide aprobación", lambda: replace(cancelar, riesgo="navegacion")),
            ("no concuerdan", lambda: replace(cancelar, riesgo="accion")),
            ("la preparación no devuelve", lambda: replace(
                lanzar, aprobacion=replace(lanzar.aprobacion, solo_con="algo"))),
            ("motivo de aprobación no tipado", lambda: replace(
                lanzar, aprobacion=replace(lanzar.aprobacion, motivo="por_si_acaso"))),
        )
        for motivo, construir in casos:
            with self.subTest(motivo=motivo), self.assertRaisesRegex(ValueError, motivo):
                construir()

    def test_borrar_un_modelo_dice_que_la_papelera_existe_y_como_llegar(self):
        borrar = _operacion("modelo_borrar")
        self.assertRegex(borrar.descripcion, "Papelera.*Inventario › Eliminar")
        for idioma, papelera, donde in (("es", "a la Papelera", "Inventario › Eliminar"),
                                        ("en", "to the Trash", "Inventory › Delete"), ("zh-Hans", "废纸篓", "“清单”›“删除”")):
            with self.subTest(idioma=idioma):
                efecto = borrar.aprobacion.efecto[idioma]
                self.assertIn(donde, efecto)
                self.assertGreaterEqual(efecto.count(papelera), 2, "dice que este borrado no va y cuál sí")
        self.assertIn("Papelera", _operacion("actividad_ver").descripcion)
        self.assertIn("la vacía ella desde el Finder", _operacion("galeria_ver").descripcion)

    def test_el_modo_seguro_avisa_antes_de_que_detiene_el_chat_y_de_quien_lo_quita(self):
        efecto = _operacion("modo_seguro_activar").aprobacion.efecto
        for idioma, chat, donde in (("es", "El chat se detiene", "Ajustes › Modo seguro"),
                                    ("en", "Chat stops", "Settings › Safe mode"), ("zh-Hans", "聊天将停止", "“设置”›“安全模式”")):
            with self.subTest(idioma=idioma):
                self.assertIn(chat, efecto[idioma])
                self.assertIn(donde, efecto[idioma])

    def test_el_asistente_no_puede_apagar_las_tareas_que_lo_sirven(self):
        ordenes = {forma for op in co.CATALOGO if op.ejecucion for forma in op.formas()}
        self.assertIn(("modelos-control", "agentes", "activar", "--json"), ordenes)
        self.assertFalse([o for o in ordenes if o[1:3] in (("agentes", "retirar"), ("agentes", "desinstalar"))])

    def test_un_texto_largo_se_continua_y_no_comparte_vista_con_una_lista(self):
        leer = _operacion("transcripcion_leer")
        self.assertIn("desde", leer.entrada["properties"])
        self.assertNotIn("filtro", leer.entrada["properties"])
        mezcla = replace(leer.ejecucion.vista, lista="salidas", campos={"tipo": "tipo"})
        with self.assertRaisesRegex(ValueError, "se lee solo"):
            replace(leer, ejecucion=replace(leer.ejecucion, vista=mezcla))

    def test_el_texto_de_la_aprobacion_no_se_puede_declarar_mal(self):
        lanzar = _operacion("entrenamiento_lora_lanzar")

        def con_efecto(es, en=None, zh=None):
            return replace(lanzar, aprobacion=replace(lanzar.aprobacion, efecto=textos(es, en or es, zh or es)))

        casos = (
            ("va entre comillas", lambda: con_efecto("Entrena con {carpeta}")),
            ("no es un argumento", lambda: con_efecto("Entrena «{otra}»")),
            ("no dice lo mismo", lambda: con_efecto("Usa «{carpeta}»", "Uses a folder")),
            ("consulta previa", lambda: replace(lanzar, aprobacion=replace(lanzar.aprobacion, previa=None))),
            ("no cabe en el texto", lambda: replace(
                _operacion("modelo_mantener"), aprobacion=replace(
                    lanzar.aprobacion, previa=None, objeto=textos("a", "b", "c"),
                    efecto=textos(*["Cambia a {mantener}"] * 3)))),
            ("tres idiomas", lambda: replace(lanzar, aprobacion=replace(
                lanzar.aprobacion, efecto={"es": "Entrena"}))),
        )
        for motivo, construir in casos:
            with self.subTest(motivo=motivo), self.assertRaisesRegex(ValueError, motivo):
                construir()

    def test_la_consulta_previa_solo_puede_leer(self):
        lanzar = _operacion("entrenamiento_lora_lanzar")
        planificar = _operacion("entrenamiento_lora_planificar")
        with self.assertRaisesRegex(ValueError, "no es una lectura"):
            co.validar_catalogo([lanzar, replace(planificar, riesgo="accion")])
        with self.assertRaisesRegex(ValueError, "no es una lectura"):
            co.validar_catalogo([lanzar])
        sin_dato = replace(lanzar, aprobacion=replace(
            lanzar.aprobacion, efecto=textos(*["Descarga {previa.gigas}"] * 3)))
        with self.assertRaisesRegex(ValueError, "no devuelve gigas"):
            co.validar_catalogo([sin_dato, planificar])

    def test_cada_comando_de_la_interfaz_declara_su_riesgo(self):
        self.assertEqual({comando.riesgo for comando in interfaz.COMANDOS.values()}, {"navegacion", "accion"})
        self.assertIsNone(_operacion("ui_comando").aprobacion)
        with self.assertRaisesRegex(ValueError, "no declara su riesgo"):
            interfaz.operacion_comando({"ver.nuevo": interfaz.ComandoUI("Hace algo", "")})

    def test_un_comando_destructivo_pide_aprobacion_sin_arrastrar_a_los_demas(self):
        vaciar = interfaz.ComandoUI("Vacía la papelera", "potencialmente_destructiva",
                                    textos("vaciar la papelera", "empty the trash", "清空废纸篓"))
        operacion = interfaz.operacion_comando({**interfaz.COMANDOS, "galeria.vaciar": vaciar})
        self.assertEqual(operacion.riesgo, "potencialmente_destructiva")
        self.assertNotIn("galeria.vaciar", operacion.aprobacion.salvo["comando"])
        self.assertIn("ver.tema.brida", operacion.aprobacion.salvo["comando"])
        with self.assertRaisesRegex(ValueError, "texto de «galeria.vaciar»"):
            interfaz.operacion_comando({"galeria.vaciar": replace(vaciar, efecto={})})


class TestEsquemasYOrdenes(unittest.TestCase):
    """Una operación que dejaría algo sin validar no carga."""

    def setUp(self):
        exigir_aislado(self)

    def test_un_esquema_que_nadie_valida_no_carga(self):
        casos = (
            ("nadie valida format", {"type": "string", "format": "uri"}),
            ("nadie valida pattern", {"type": "integer", "pattern": "^1$"}),
            ("nadie valida oneOf", {"type": "string", "oneOf": []}),
            ("nadie valida uniqueItems", {"type": "array", "items": {"type": "string"}, "uniqueItems": True}),
            ("tipo de esquema no admitido", {"type": ["string", "null"]}),
            ("tipo de esquema no admitido", {"description": "sin tipo"}),
            ("tipo de esquema no admitido", {"type": "array"}),
            ("minimum no es un entero", {"type": "integer", "minimum": "1"}),
            ("maxLength no es un tamaño", {"type": "string", "maxLength": -1}),
            ("cubre el valor entero", {"type": "string", "pattern": "[a-z]+"}),
            ("Rust no admite", {"type": "string", "pattern": "^(?!x)[a-z]+$"}),
            ("no admite otras", {"type": "object", "properties": {}}),
            ("nadie valida format", {"type": "array", "items": {"type": "string", "format": "uri"}}),
            ("no cumple su esquema", {"type": "integer", "maximum": 3, "default": 4}),
        )
        estado = _operacion("ui_estado")
        for motivo, spec in casos:
            with self.subTest(spec=spec), self.assertRaisesRegex(ValueError, motivo):
                replace(estado, entrada=objeto({"valor": spec}))

    def test_una_orden_no_admite_texto_libre_ni_argumentos_que_puedan_faltar(self):
        mantener = _operacion("modelo_mantener")

        def con(argumentos, propiedades, requeridas=("valor",)):
            return replace(mantener, entrada=objeto(propiedades, requeridas), auditoria=None,
                           ejecucion=co.Ejecucion(argumentos))

        libre, cerrado = {"type": "string"}, {"type": "string", "enum": ["a"]}
        casos = (
            ("texto libre", lambda: con(("{valor}",), {"valor": libre})),
            ("puede faltar", lambda: con(("{valor}",), {"valor": cerrado}, ())),
            ("no es un argumento", lambda: con(("{otro}",), {"valor": cerrado})),
            ("ocupa su token entero", lambda: con(("--x={valor}",), {"valor": cerrado})),
            ("la elección no cubre", lambda: con((segun("valor", si=["a"], no=[]),), {"valor": cerrado})),
            ("sin ruta", lambda: replace(mantener, orden_cli=("/tmp/modelos-control", "retencion"))),
            ("cómo se ejecuta", lambda: replace(mantener, ejecucion=None)),
        )
        for motivo, construir in casos:
            with self.subTest(motivo=motivo), self.assertRaisesRegex(ValueError, motivo):
                construir()
        opcional = con((("--valor", "{valor}"),), {"valor": cerrado}, ())
        self.assertEqual(opcional.formas(), {("modelos-control", "retencion"),
                                             ("modelos-control", "retencion", "--valor", "<v>")})


class TestOrdenLectura(unittest.TestCase):
    """`modelos-control operaciones --json` publica el catálogo sin tocar nada."""

    def setUp(self):
        exigir_aislado(self)
        self.cli = cargar_cli(RUTA_CLI)

    def test_operaciones_json_publica_el_catalogo(self):
        with mock.patch.object(sys, "argv", [str(RUTA_CLI), "operaciones", "--json"]):
            salida = io.StringIO()
            with mock.patch.object(sys, "stdout", salida):
                codigo = self.cli.main()
        self.assertEqual(codigo, 0)
        datos = json.loads(salida.getvalue())
        self.assertEqual(datos, co.catalogo_a_json())

    def test_operaciones_sin_json_no_ejecuta_nada(self):
        with mock.patch.object(sys, "argv", [str(RUTA_CLI), "operaciones"]):
            salida = io.StringIO()
            with mock.patch.object(sys, "stdout", salida), mock.patch.object(sys, "stderr", io.StringIO()):
                codigo = self.cli.main()
        self.assertEqual(codigo, 2)
        self.assertIn("operaciones --json", salida.getvalue())


if __name__ == "__main__":
    unittest.main()
