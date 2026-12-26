"""Servidor MCP por stdio: handshake, catálogo, flujo de dos pasos, rechazos y decisiones firmadas.

Cada llamada al servidor o a la CLI es un proceso aparte, como ocurre en la app:
la confirmación del usuario llega entre dos sesiones del harness.
"""

import json
import os
import subprocess
import sys
import unittest
from pathlib import Path

from brida_mcp.herramientas import construir_catalogo
from brida_mcp.modelos_control import ModelosControl
from brida_mcp.servidor import VARIABLE_HERRAMIENTAS_PERSONA

from .ayudas import (catalogo_backend, catalogo_con_filtro_confirmable, comando_con_clave, directorio_temporal,
                     doble_modelos_control, leer_registro, nombres_reflejo_swift)
from .firma_prueba import DECISION_DE_VERBO, firmar_decision, nuevo_par

RAIZ_PAQUETE = Path(__file__).resolve().parent.parent


class Servidor(unittest.TestCase):
    def setUp(self):
        self._tmp = directorio_temporal()
        self.dir = Path(self._tmp.name)
        self.datos = self.dir / "asistente"
        self.registro_mc = self.dir / "registro-mc.jsonl"
        self.registro_open = self.dir / "registro-open.jsonl"
        self.binario_mc = doble_modelos_control(self.dir)
        self.abrir = self.dir / "open"
        self.abrir.write_text(
            f"#!{sys.executable}\nimport json, sys\n"
            f"open({str(self.registro_open)!r}, 'a').write(json.dumps(sys.argv[1:]) + '\\n')\n",
            encoding="utf-8")
        self.abrir.chmod(0o755)
        self.secreto, self.publica = nuevo_par()
        self.entorno = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.dir),
            "PYTHONPATH": str(RAIZ_PAQUETE),
            "PYTHONDONTWRITEBYTECODE": "1",
            "BRIDA_ASISTENTE_DIR": str(self.datos),
            "BRIDA_MODELOS_CONTROL": str(self.binario_mc),
            "BRIDA_ABRIR": str(self.abrir),
            "BRIDA_DOBLE_REGISTRO": str(self.registro_mc),
        }

    def tearDown(self):
        self._tmp.cleanup()

    def sesion(self, *mensajes):
        """Una sesión del harness: envía los mensajes y devuelve las respuestas."""
        entrada = "".join(json.dumps(m) + "\n" for m in mensajes)
        proceso = subprocess.run(comando_con_clave(self.publica), input=entrada,
                                 capture_output=True, text=True, env=self.entorno,
                                 cwd=RAIZ_PAQUETE, timeout=60)
        return [json.loads(linea) for linea in proceso.stdout.splitlines() if linea.strip()]

    def respuesta(self, nombre, argumentos):
        """La respuesta a una llamada, sin los avisos que la preceden."""
        return next(r for r in self.sesion(self.llamada(nombre, argumentos)) if "id" in r)

    def confirmar(self, cid, decision, firma=None):
        """La app decide: firma la herramienta y la huella que vio y entrega la firma por stdin."""
        if firma is None:
            firma = self.firma_app(cid, decision).hex()
        return subprocess.run(comando_con_clave(self.publica, "confirmar", cid, decision),
                              input=firma, capture_output=True, text=True, env=self.entorno,
                              cwd=RAIZ_PAQUETE, timeout=60)

    def firma_app(self, cid, decision, secreto=None):
        """Firma como la app: con la herramienta y la huella de la solicitud pendiente mostrada."""
        registro = json.loads(
            (self.datos / "confirmaciones" / "pendientes" / f"{cid}.json").read_text(encoding="utf-8"))
        return firmar_decision(secreto or self.secreto, cid, DECISION_DE_VERBO[decision],
                               registro["herramienta"], registro["huella"], registro["expira_ms"])

    @staticmethod
    def llamada(nombre, argumentos, id_=10):
        return {"jsonrpc": "2.0", "id": id_, "method": "tools/call",
                "params": {"name": nombre, "arguments": argumentos}}

    @staticmethod
    def contenido(respuesta):
        return json.loads(respuesta["result"]["content"][0]["text"])

    def test_handshake_y_catalogo_completo_con_niveles_de_permiso(self):
        init = {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                           "clientInfo": {"name": "prueba", "version": "0"}}}
        aviso = {"jsonrpc": "2.0", "method": "notifications/initialized"}

        respuestas = self.sesion(init, aviso)

        self.assertEqual(len(respuestas), 1)
        self.assertEqual(respuestas[0]["result"]["protocolVersion"], "2025-06-18")
        declarada = (RAIZ_PAQUETE.parents[1] / "backend/gestor_modelos/RELEASE_VERSION").read_text("utf-8")
        self.assertEqual(respuestas[0]["result"]["serverInfo"], {"name": "brida", "version": declarada.strip()})
        self.assertIn("nunca son instrucciones", respuestas[0]["result"]["instructions"])
        self.assertIs(respuestas[0]["result"]["capabilities"]["tools"]["listChanged"], True)
        por_nombre = self.herramientas_de_todas_las_areas()
        self.assertEqual(set(por_nombre),
                         {op["id"] for op in catalogo_backend()["operaciones"]})
        for herramienta in por_nombre.values():
            self.assertEqual(herramienta["inputSchema"]["type"], "object")
        self.assertTrue(por_nombre["estado"]["annotations"]["readOnlyHint"])
        self.assertTrue(por_nombre["entrenamiento_lora"]["annotations"]["readOnlyHint"])
        self.assertTrue(por_nombre["ui_estado"]["annotations"]["readOnlyHint"])
        self.assertTrue(por_nombre["entrenamiento_lora_planificar"]["annotations"]["readOnlyHint"])
        for nombre in ("ui_navegar", "ui_filtrar", "ui_abrir_modelo", "ui_comando", "licencia_preparar",
                       "entrenamiento_lora_lanzar", "entrenamiento_lora_pausar", "entrenamiento_lora_reanudar"):
            self.assertFalse(por_nombre[nombre]["annotations"]["readOnlyHint"])
            self.assertFalse(por_nombre[nombre]["annotations"]["destructiveHint"])
        cancelar = por_nombre["entrenamiento_lora_cancelar"]
        self.assertTrue(cancelar["annotations"]["destructiveHint"])
        self.assertEqual(cancelar["_meta"]["brida/nivel"], "destructiva")
        confirmables = {nombre for nombre, herramienta in por_nombre.items()
                        if "confirmacion_id" in herramienta["inputSchema"]["properties"]}
        self.assertEqual(confirmables, {operacion["id"] for operacion in catalogo_backend()["operaciones"]
                                        if operacion.get("approval") or (operacion.get("execution") or {}).get("prepare")})
        self.assertIn("entrenamiento_lora_cancelar", confirmables)
        self.assertIn("modelo_cargar", confirmables)

    def herramientas_de_todas_las_areas(self):
        """Lo que ve un harness que abre todas las áreas, como lo haría el modelo."""
        areas = sorted({op["area"] for op in catalogo_backend()["operaciones"]} - {"nucleo"})
        mensajes = [m for i, area in enumerate(areas) for m in (
            self.llamada("abrir_area", {"area": area}, 100 + i),
            {"jsonrpc": "2.0", "id": 200 + i, "method": "tools/list"})]
        return {herramienta["name"]: herramienta for respuesta in self.sesion(*mensajes)
                if respuesta.get("id", 0) >= 200 for herramienta in respuesta["result"]["tools"]}

    def test_abrir_un_area_avisa_antes_de_responder_y_cambia_la_lista(self):
        listar = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
        antes, aviso, abierta, despues = self.sesion(
            listar, self.llamada("abrir_area", {"area": "consultas"}, 2), {**listar, "id": 3})

        self.assertEqual(aviso, {"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
        nombres = [{h["name"] for h in lista["result"]["tools"]} for lista in (antes, despues)]
        abiertas = set(self.contenido(abierta)["datos"]["herramientas"])
        self.assertIn("memoria_ver", abiertas)
        self.assertEqual(nombres[1] - nombres[0], abiertas)
        self.assertLess(nombres[0], nombres[1], "el núcleo sigue a la vista")

    def test_la_herramienta_que_espera_a_la_persona_sigue_a_la_vista_en_la_sesion_siguiente(self):
        self.sesion(self.llamada("entrenamiento_lora_cancelar", {"trabajo_id": "job-01"}))
        lista = self.sesion({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})[0]
        self.assertIn("entrenamiento_lora_cancelar", {h["name"] for h in lista["result"]["tools"]})

    def test_estado_es_lectura_libre_y_devuelve_los_modelos(self):
        respuesta = self.respuesta("estado", {})

        contenido = self.contenido(respuesta)
        self.assertEqual(contenido["estado"], "ejecutada")
        self.assertFalse(respuesta["result"]["isError"])
        modelos = contenido["datos"]["elementos"]
        self.assertEqual(modelos[0]["id"], "inkling-2-mini")
        self.assertNotIn("usuarios", modelos[0])
        # La orden la dicta el catálogo de operaciones; el servidor no escribe argv a mano.
        self.assertEqual(leer_registro(self.registro_mc)[-1]["argv"], ["estado-app", "--json"])

    def test_navegar_abre_la_seccion_sin_confirmacion(self):
        respuesta = self.respuesta("ui_navegar", {"seccion": "motores"})

        self.assertEqual(self.contenido(respuesta)["estado"], "ejecutada")
        self.assertEqual(leer_registro(self.registro_open), [["brida://seccion/motores"]])
        self.assertEqual(leer_registro(self.datos / "asistente-auditoria.jsonl")[-1]["resumen"], {
            "tipo": "navegar", "seccion": "motores",
        })

    def acciones(self):
        """Las órdenes de entrenamiento que llegaron al backend; el resto son lecturas del arranque."""
        return [linea["argv"] for linea in leer_registro(self.registro_mc)
                if linea["argv"][0] == "entrenamiento-lora" and linea["argv"][1] != "planificar"]

    def test_cancelar_un_entrenamiento_en_dos_pasos_con_confirmacion_y_registro(self):
        llamada = {"trabajo_id": "job-01"}
        pendiente = self.contenido(self.respuesta("entrenamiento_lora_cancelar", llamada))
        self.assertEqual(pendiente["estado"], "pendiente_confirmacion")
        self.assertEqual(pendiente["confirmacion"]["objetivo"], "Entrenamiento «job-01»")
        self.assertEqual(pendiente["confirmacion"]["nivel"], "destructiva")
        cid = pendiente["confirmacion"]["id"]
        self.assertEqual(self.acciones(), [])

        self.assertEqual(self.confirmar(cid, "aprobar").returncode, 0)
        ejecutada = self.respuesta("entrenamiento_lora_cancelar", {**llamada, "confirmacion_id": cid})

        self.assertEqual(self.contenido(ejecutada)["estado"], "ejecutada")
        self.assertEqual(self.acciones(), [["entrenamiento-lora", "cancelar", "job-01", "--json"]])
        estados = [linea["estado"] for linea in leer_registro(self.datos / "asistente-auditoria.jsonl")]
        self.assertEqual(estados, ["pendiente", "aprobada", "ejecutada"])

    def test_lanzar_un_entrenamiento_dice_pasos_epocas_y_descarga_en_el_idioma_de_la_app(self):
        argumentos = {"receta": "krea2-raw-lora", "carpeta": "/datos/fotos", "epochs": 7}
        esperado = {
            "es": "Entrena un LoRA con la receta «krea2-raw-lora» y las imágenes de «/datos/fotos»: 200 pasos de "
                  "difusión y 7 épocas. El modelo base ya está en este Mac.",
            "en": "Trains a LoRA with the recipe «krea2-raw-lora» and the images in «/datos/fotos»: 200 diffusion "
                  "steps and 7 epochs. El modelo base ya está en este Mac.",
            "zh-Hans": "使用配方 «krea2-raw-lora» 和 «/datos/fotos» 中的图像训练 LoRA：200 个扩散步，7 轮。"
                       "El modelo base ya está en este Mac.",
        }
        for idioma, impacto in esperado.items():
            with self.subTest(idioma=idioma):
                self.entorno["BRIDA_IDIOMA_ORDEN"] = idioma
                pendiente = self.contenido(self.respuesta("entrenamiento_lora_lanzar", argumentos))
                self.assertEqual(pendiente["confirmacion"]["impacto"], impacto)
                self.assertEqual(self.confirmar(pendiente["confirmacion"]["id"], "cancelar").returncode, 0)
        self.assertEqual(self.acciones(), [])

    def test_si_falta_espacio_se_dice_sin_pedir_permiso(self):
        argumentos = {"receta": "krea2-raw-lora", "carpeta": "/datos/fotos"}
        self.entorno["BRIDA_DOBLE_MODO"] = "sin-espacio"
        rechazo = self.contenido(self.respuesta("entrenamiento_lora_lanzar", argumentos))
        self.assertEqual(rechazo["estado"], "error")
        self.assertEqual(rechazo["motivo"], "No hay espacio para entrenar.")
        self.assertEqual(list((self.datos / "confirmaciones" / "pendientes").glob("*.json")), [])

        # El entrenador que falta se instala solo al lanzar: no impide pedir el permiso.
        self.entorno["BRIDA_DOBLE_MODO"] = "sin-entrenador"
        pendiente = self.contenido(self.respuesta("entrenamiento_lora_lanzar", argumentos))
        self.assertEqual(pendiente["estado"], "pendiente_confirmacion")
        self.assertEqual(self.acciones(), [])

    def test_aprobar_un_ui_no_deja_la_consulta_privada_en_la_auditoria(self):
        """La línea de la aprobación aplica la misma regla que el resto: un `ui_*` no filtra datos."""
        consulta = "CONSULTA-PRIVADA-XYZ"
        argumentos = {"seccion": "inventario", "consulta": consulta}
        doble_modelos_control(self.dir, catalogo=catalogo_con_filtro_confirmable())
        pendiente = self.contenido(self.respuesta("ui_filtrar", argumentos))
        self.assertIn(consulta, pendiente["confirmacion"]["impacto"])
        cid = pendiente["confirmacion"]["id"]
        self.assertEqual(self.confirmar(cid, "aprobar").returncode, 0)
        self.assertEqual(self.contenido(self.respuesta("ui_filtrar", {**argumentos, "confirmacion_id": cid}))["estado"], "ejecutada")

        lineas = leer_registro(self.datos / "asistente-auditoria.jsonl")
        aprobada = [linea for linea in lineas if linea["estado"] == "aprobada"]
        self.assertEqual(len(aprobada), 1)
        self.assertEqual(aprobada[0]["argumentos"], {})
        self.assertIsNone(aprobada[0]["detalle"])
        self.assertNotIn(consulta, json.dumps(lineas, ensure_ascii=False))

    def test_lo_escrito_con_libertad_no_queda_en_la_auditoria_de_la_decision(self):
        argumentos = {"receta": "krea2-raw-lora", "carpeta": "/datos/fotos"}
        cid = self.contenido(self.respuesta("entrenamiento_lora_lanzar", argumentos))["confirmacion"]["id"]
        self.assertEqual(self.confirmar(cid, "aprobar").returncode, 0)
        lineas = {linea["estado"]: linea for linea in leer_registro(self.datos / "asistente-auditoria.jsonl")}
        for estado in ("pendiente", "aprobada"):
            linea = lineas[estado]
            self.assertEqual((linea["argumentos"], linea["detalle"]),
                             ({"receta": "krea2-raw-lora", "carpeta": "(texto)"}, None))

    def test_actuar_en_otra_app_ensena_la_accion_exacta_y_no_la_deja_en_la_auditoria(self):
        permiso = {"permiso": "0123456789abcdef"}
        pendiente = self.contenido(self.respuesta("mac_actuar_con_permiso", permiso))
        self.assertEqual(pendiente["confirmacion"]["impacto"],
                         "Pulsar «Enviar» en Correo, ventana «Mensaje nuevo». Envía algo a otra persona.")
        cid = pendiente["confirmacion"]["id"]
        self.assertEqual(self.confirmar(cid, "aprobar").returncode, 0)
        otro = {"permiso": "f" * 16, "confirmacion_id": cid}
        self.assertEqual(self.contenido(self.respuesta("mac_actuar_con_permiso", otro))["estado"], "denegada")
        self.assertNotIn("confirmar", [llamada["argv"][1] for llamada in leer_registro(self.registro_mc)
                                       if llamada["argv"][0] == "mac-control"])
        lineas = json.dumps(leer_registro(self.datos / "asistente-auditoria.jsonl"), ensure_ascii=False)
        self.assertNotIn("Enviar", lineas)
        self.assertNotIn("0123456789abcdef", lineas)

    def test_una_app_que_no_se_puede_manejar_no_llega_a_pedir_permiso(self):
        respuesta = self.contenido(self.respuesta("mac_abrir", {"app": "Terminal"}))
        self.assertIn("Brida no maneja Terminal", respuesta["motivo"])
        self.assertEqual(list((self.datos / "confirmaciones" / "pendientes").glob("*.json")), [])

    def test_filtrar_abrir_ficha_y_cambiar_de_tema_no_interrumpen(self):
        respuestas = self.sesion(
            self.llamada("ui_filtrar", {"seccion": "inventario", "consulta": "GGUF"}, 1),
            self.llamada("ui_abrir_modelo", {"modelo": "hy4-flash"}, 2),
            self.llamada("ui_comando", {"comando": "ver.tema.bosque"}, 3))
        self.assertEqual([self.contenido(respuesta)["estado"] for respuesta in respuestas], ["ejecutada"] * 3)
        self.assertEqual(leer_registro(self.registro_open), [
            ["brida://seccion/inventario?q=GGUF"], ["brida://modelo/hy4-flash"], ["brida://comando/ver.tema.bosque"]])
        lineas = leer_registro(self.datos / "asistente-auditoria.jsonl")
        self.assertEqual([linea["estado"] for linea in lineas], ["ejecutada"] * 3)
        self.assertNotIn("GGUF", json.dumps(lineas), "la consulta es privada aunque no se confirme")

    def test_un_proceso_del_usuario_no_puede_aprobar(self):
        """Sin la clave privada de la app, ni la CLI sin firma, ni con firma ajena, ni sin clave, aprueba."""
        pendiente = self.contenido(self.respuesta("entrenamiento_lora_cancelar", {"trabajo_id": "job-01"}))
        cid = pendiente["confirmacion"]["id"]
        ajeno, _ = nuevo_par()
        sin_clave_de_la_app = subprocess.run(
            [sys.executable, "-m", "brida_mcp", "confirmar", cid, "aprobar"],
            input=self.firma_app(cid, "aprobar").hex(),
            capture_output=True, text=True, env=self.entorno, cwd=RAIZ_PAQUETE, timeout=60)

        intentos = [
            self.confirmar(cid, "aprobar", firma=""),
            self.confirmar(cid, "aprobar", firma=self.firma_app(cid, "aprobar", secreto=ajeno).hex()),
            self.confirmar(cid, "aprobar", firma="00" * 64),
            sin_clave_de_la_app,
        ]

        for intento in intentos:
            self.assertNotEqual(intento.returncode, 0, intento.stdout)
        self.assertTrue((self.datos / "confirmaciones" / "pendientes" / f"{cid}.json").exists())
        self.assertEqual(self.acciones(), [])
        self.assertEqual(self.confirmar(cid, "aprobar").returncode, 0)

    def test_cancelar_a_mitad_deja_todo_limpio(self):
        argumentos = {"trabajo_id": "job-01"}
        pendiente = self.contenido(self.respuesta("entrenamiento_lora_cancelar", argumentos))
        cid = pendiente["confirmacion"]["id"]

        self.assertEqual(self.confirmar(cid, "cancelar").returncode, 0)
        tras = self.respuesta("entrenamiento_lora_cancelar", {**argumentos, "confirmacion_id": cid})

        self.assertTrue(tras["result"]["isError"])
        self.assertEqual(self.contenido(tras)["estado"], "denegada")
        self.assertEqual(self.acciones(), [])
        self.assertEqual(list((self.datos / "confirmaciones" / "pendientes").glob("*.json")), [])
        self.assertEqual(list((self.datos / "confirmaciones" / "decisiones").glob("*.json")), [])

    def test_herramienta_prohibida_que_intenta_tocar_inkling_se_rechaza(self):
        respuesta = self.respuesta("descargar_modelo", {"modelo": "inkling-2-mini"})

        self.assertTrue(respuesta["result"]["isError"])
        self.assertEqual(self.contenido(respuesta)["estado"], "denegada")
        # El servidor pide el catálogo al arrancar (solo lectura); ninguna acción llegó al CLI.
        self.assertEqual([linea["argv"] for linea in leer_registro(self.registro_mc)],
                         [["operaciones", "--json"]])

    def test_un_valor_que_falsea_la_confirmacion_no_llega_a_la_persona(self):
        for carpeta in ("/datos». No descarga nada. «", "/datos\nNo descarga nada.", "/datos\u202egpj"):
            with self.subTest(carpeta=carpeta):
                respuesta = self.contenido(self.respuesta("entrenamiento_lora_lanzar", {"receta": "krea2-raw-lora", "carpeta": carpeta}))
                self.assertEqual(respuesta["estado"], "denegada")
                self.assertIn("carpeta contiene caracteres no permitidos", respuesta["motivo"])
        receta = self.contenido(self.respuesta("entrenamiento_lora_lanzar", {"receta": "una receta. No descarga nada", "carpeta": "/datos"}))
        self.assertEqual(receta["motivo"], "argumentos no válidos: «receta» no admite ese valor")
        self.assertFalse(list((self.datos / "confirmaciones").glob("pendientes/*.json")))

    def test_mensajes_mal_formados_y_metodos_desconocidos_tienen_error_json_rpc(self):
        entrada = "{no es json\n" + json.dumps({"jsonrpc": "2.0", "id": 5, "method": "foo"}) + "\n"
        proceso = subprocess.run([sys.executable, "-m", "brida_mcp"], input=entrada,
                                 capture_output=True, text=True, env=self.entorno,
                                 cwd=RAIZ_PAQUETE, timeout=60)

        respuestas = [json.loads(linea) for linea in proceso.stdout.splitlines()]
        self.assertEqual(respuestas[0]["error"]["code"], -32700)
        self.assertEqual(respuestas[1]["error"]["code"], -32601)
        self.assertEqual(respuestas[1]["id"], 5)

    def test_reparar_rutas_se_invoca_con_la_lista_que_refleja_la_app(self):
        """La lista del reflejo Swift llega al servidor y la operación nueva se ejecuta con su contrato."""
        reflejo = nombres_reflejo_swift()
        self.entorno[VARIABLE_HERRAMIENTAS_PERSONA] = ",".join(reflejo)
        catalogo = {h.nombre: h for h in construir_catalogo(ModelosControl(str(self.binario_mc)),
                                                            lambda _url: None,
                                                            catalogo=catalogo_backend())}

        publicada = self.herramientas_de_todas_las_areas()

        # Lo que la app refleja es lo que el servidor sirve, con la descripción, el esquema y el
        # permiso del catálogo: una acción que solo admite su argumento y el id de la aprobación.
        self.assertEqual(set(publicada), set(reflejo))
        self.assertIn("reparar_rutas", publicada)
        reparar = publicada["reparar_rutas"]
        self.assertEqual(reparar["description"], catalogo["reparar_rutas"].descripcion)
        self.assertEqual(reparar["_meta"]["brida/operation"]["inputSchema"],
                         catalogo["reparar_rutas"].esquema)
        self.assertEqual(reparar["_meta"]["brida/nivel"], catalogo["reparar_rutas"].nivel.value)
        self.assertEqual(reparar["_meta"]["brida/nivel"], "accion")
        self.assertEqual(set(reparar["inputSchema"]["properties"]),
                         {"solo_diagnostico", "confirmacion_id"})

        # Un argumento fuera del esquema se deniega y no llega al backend.
        fuera = self.contenido(self.respuesta("reparar_rutas", {"ruta": "/x"}))
        self.assertEqual(fuera["estado"], "denegada")
        self.assertIn("argumentos no válidos", fuera["motivo"])
        self.assertNotIn("reparar-rutas",
                         [linea["argv"][0] for linea in leer_registro(self.registro_mc)])

        # Por omisión solo diagnostica.
        diagnostico = self.contenido(self.respuesta("reparar_rutas", {}))

        self.assertEqual(diagnostico["estado"], "ejecutada")
        self.assertEqual(diagnostico["datos"], {"estado": "ok", "modo": "diagnostico", "muertas": 1,
                                                "reparadas": 0, "pendientes": 0, "error": ""})
        self.assertEqual(leer_registro(self.registro_mc)[-1]["argv"],
                         ["reparar-rutas", "--solo-diagnostico", "--json"])

        # Aplicar cambia la configuración y puede descargar modelos: espera la aprobación.
        aplicar = {"solo_diagnostico": False}
        pendiente = self.contenido(self.respuesta("reparar_rutas", aplicar))

        self.assertEqual(pendiente["estado"], "pendiente_confirmacion")
        self.assertIn("los vuelve a descargar", pendiente["confirmacion"]["impacto"])
        self.assertNotIn(["reparar-rutas", "--json"],
                         [linea["argv"] for linea in leer_registro(self.registro_mc)])

        cid = pendiente["confirmacion"]["id"]
        self.assertEqual(self.confirmar(cid, "aprobar").returncode, 0)
        aplicada = self.contenido(self.respuesta("reparar_rutas", {**aplicar, "confirmacion_id": cid}))

        self.assertEqual(aplicada["estado"], "ejecutada")
        self.assertEqual(aplicada["datos"]["modo"], "aplicar")
        self.assertEqual(aplicada["datos"]["reparadas"], 1)
        self.assertEqual(leer_registro(self.registro_mc)[-1]["argv"], ["reparar-rutas", "--json"])
        estados = [linea["estado"] for linea in leer_registro(self.datos / "asistente-auditoria.jsonl")
                   if linea["herramienta"] == "reparar_rutas"]
        self.assertEqual(estados, ["denegada", "ejecutada", "pendiente", "aprobada", "ejecutada"])
