"""Comportamiento del núcleo: esquema, niveles de permiso, confirmaciones y auditoría."""

import json
import re
import unittest
from dataclasses import replace
from pathlib import Path
from unittest import mock

from brida_mcp.nucleo import ErrorHerramienta, Herramienta, Invocador, Nivel, auditables, validar_argumentos
from brida_mcp.confirmaciones import Confirmaciones
from brida_mcp.auditoria import Auditoria
from brida_mcp.marcas import DE_FUERA, HABLADO, PRIVADO, Marcas
from brida_mcp.herramientas import construir_catalogo
from brida_mcp.modelos_control import ModelosControl, Preparado
from brida_mcp.procedencia import ARCHIVO, Procedencia

from .ayudas import catalogo_backend, directorio_temporal
from .firma_prueba import firmar_pendiente, nuevo_par

ESQUEMA_VACIO = {"type": "object", "properties": {}, "additionalProperties": False}
ESQUEMA_MODELO = {
    "type": "object",
    "properties": {"modelo": {"type": "string", "maxLength": 80}},
    "required": ["modelo"],
    "additionalProperties": False,
}
ESQUEMA_SECCION = {
    "type": "object",
    "properties": {"seccion": {"type": "string", "enum": ["motores", "inventario"]}},
    "required": ["seccion"],
    "additionalProperties": False,
}

# Consultas que solo hablan de Brida, del Mac o de modelos: ni lo que la persona escribe, crea o guarda, ni cómo lo llama.
NO_ENSENAN_NADA_SUYO = """
    abrir_area ui_estado estado salud_ver memoria_ver disco_ver descargas_ver trabajo_ver actividad_ver consumo_ver
    registros_ver cuentas_ver base_estado base_version cargas_ver modelo_prever actualizaciones_ver modelos_ejecutables
    modelos_recomendados modelo_variantes descarga_planear puesta_en_marcha_planear puesta_en_marcha_ver
    descargas_ajustes_ver modelos_tamano modelo_archivos conversion_formatos conversion_ver motores_ver componentes_ver
    aceleracion_ver api_ver servidores_ver servidor_ver velocidad_ver aprendizaje_ver retencion_ver rendimiento_ver
    imagenes_de_partida imagenes_para_3d audios_de_partida flujos_ver flujo_ver comfyui_nodos_ver prompt_mejorar chat_ver voces_ver
    brida_buscar modelos_buscar modelo_ficha modelo_cabe imagenes_parecidas x_novedades indice_ver diagnostico_ver
    salud_informe limpieza_ver chats_en_disco_ver espacio_retenido_ver tareas_fondo_ver herramientas_ver autopiloto_ver
    autopiloto_diagnosticar autopiloto_registros actualizacion_automatica_ver entrenamiento_lora_planificar mac_estado
    mac_app harnesses_ver harness_conexiones preferencias_ver puertos_ver red_local_ver procesos_sueltos_ver
"""


class Banco(unittest.TestCase):
    def setUp(self):
        self._tmp = directorio_temporal()
        self.dir = Path(self._tmp.name)
        self.reloj = [1_000.0]
        self.auditoria = Auditoria(self.dir / "asistente-auditoria.jsonl", ahora=lambda: self.reloj[0])
        self.secreto, self.publica = nuevo_par()
        self.confirmaciones = Confirmaciones(self.dir / "confirmaciones", self.publica,
                                             ahora=lambda: self.reloj[0])
        self.llamadas = []

    def tearDown(self):
        self._tmp.cleanup()

    def herramienta(self, nombre="estado", nivel=Nivel.LECTURA, esquema=ESQUEMA_VACIO,
                    datos=None, impacto=None, objetivo=lambda a: "el objeto", exige=None, **mas):
        def ejecutar(argumentos):
            self.llamadas.append((nombre, argumentos))
            return datos if datos is not None else {"ok": True}

        return Herramienta(nombre=nombre, nivel=nivel, descripcion="prueba", esquema=esquema,
                           ejecutar=ejecutar, impacto=impacto and (lambda argumentos, _preparado: impacto(argumentos)),
                           objetivo=objetivo if impacto else None, exige=exige, **mas)

    def invocador(self, *herramientas, marcas=None, procedencia=None):
        return Invocador(herramientas, self.confirmaciones, self.auditoria, marcas=marcas, espera_automatica_s=0.0,
                         procedencia=procedencia)

    def aprobar(self, cid):
        self.confirmaciones.aprobar(cid, firmar_pendiente(self.secreto, self.confirmaciones, cid, "aprobada"))

    def lineas_auditoria(self):
        ruta = self.dir / "asistente-auditoria.jsonl"
        if not ruta.exists():
            return []
        return [json.loads(linea) for linea in ruta.read_text(encoding="utf-8").splitlines()]


class BuscarFueraTrasLeerLoPrivado(Banco):
    """Una búsqueda en Internet no pregunta, salvo que en la sesión ya se haya leído algo de la persona."""

    def test_pregunta_solo_despues_de_leer_algo_privado(self):
        buscar = self.herramienta("modelos_buscar", impacto=lambda a: "Envía ese texto", tras_privado=True)
        leer = self.herramienta("coleccion_buscar", operacion={"private": True})
        sesion = self.invocador(buscar, leer, self.herramienta())
        sesion.invocar("estado", {})
        self.assertEqual(sesion.invocar("modelos_buscar", {}).estado, "ejecutada")
        sesion.invocar("coleccion_buscar", {})
        pedida = sesion.invocar("modelos_buscar", {})
        self.assertEqual(pedida.estado, "pendiente_confirmacion")
        self.aprobar(pedida.confirmacion["id"])
        self.assertEqual(sesion.invocar("modelos_buscar", {}, pedida.confirmacion["id"]).estado, "ejecutada")

    def test_lo_que_falla_al_prepararse_tambien_cuenta_como_leido(self):
        def falla(_argumentos):
            raise ErrorHerramienta("Hay más de uno: el de la clínica y el del banco")
        recuerdo = replace(self.herramienta("personal_recuerdo", operacion={"private": True}), nivel=Nivel.ACCION, preparar=falla)
        buscar = self.herramienta("modelos_buscar", impacto=lambda a: "Envía ese texto", tras_privado=True)
        sesion = self.invocador(recuerdo, buscar)
        self.assertEqual(sesion.invocar("personal_recuerdo", {}).estado, "error")
        self.assertEqual(sesion.invocar("modelos_buscar", {}).estado, "pendiente_confirmacion")

    def test_el_efecto_que_enseña_una_tarjeta_tambien_cuenta_como_leido(self):
        actuar = self.herramienta("mac_actuar_con_permiso", Nivel.ACCION, impacto=lambda a: "Envía «lo escrito»", operacion={"private": True})
        marcas = Marcas()
        self.assertEqual(self.invocador(actuar, marcas=marcas).invocar("mac_actuar_con_permiso", {}).estado, "pendiente_confirmacion")
        self.assertTrue(marcas.puesta(PRIVADO))

    def test_lo_que_falla_al_redactar_la_tarjeta_tambien_cuenta_como_leido(self):
        def falla(_argumentos):
            raise ErrorHerramienta("La ventana se titula «Informe de la clínica»")
        actuar = self.herramienta("mac_actuar_con_permiso", Nivel.ACCION, impacto=falla, operacion={"private": True})
        marcas = Marcas()
        self.assertEqual(self.invocador(actuar, marcas=marcas).invocar("mac_actuar_con_permiso", {}).estado, "error")
        self.assertTrue(marcas.puesta(PRIVADO))

    def test_navegar_a_un_catalogo_de_internet_pregunta_solo_despues_de_leer_algo_privado(self):
        filtrar = replace(self.herramienta("ui_filtrar", Nivel.NAVEGACION, impacto=lambda a: "Envía ese texto", tras_privado=True,
                                           esquema=ESQUEMA_MODELO), exige=lambda a, _p=None: a["modelo"] != "del_mac")
        leer = self.herramienta("coleccion_buscar", operacion={"private": True})
        sesion = self.invocador(filtrar, leer)
        self.assertEqual(sesion.invocar("ui_filtrar", {"modelo": "x"}).estado, "ejecutada")
        sesion.invocar("coleccion_buscar", {})
        self.assertEqual(sesion.invocar("ui_filtrar", {"modelo": "del_mac"}).estado, "ejecutada")
        self.assertEqual(sesion.invocar("ui_filtrar", {"modelo": "x"}).estado, "pendiente_confirmacion")

    def test_preparar_no_manda_fuera_un_nombre_que_la_persona_no_ha_permitido(self):
        enviados = []
        self.confirmaciones = Confirmaciones(self.dir / "confirmaciones", self.publica, ahora=lambda: self.reloj[0], max_pendientes=9)
        fase = {"execution": {"prepare": {"after_private": {"arg": "modelo", "ask": "planear"}}}}
        bajar = replace(self.herramienta("bajar", operacion=fase, esquema=ESQUEMA_MODELO), nivel=Nivel.ACCION,
                        preparar=lambda a: enviados.append(a["modelo"]) or Preparado({}, {}, {}, "h", "plan.ejecutar"))
        planear = self.herramienta("planear", impacto=lambda a: "Envía ese texto", tras_privado=True, esquema=ESQUEMA_MODELO)
        buscar = self.herramienta("buscar", datos={"items": [{"recurso": "de/fuera"}]}, operacion={"foreign": True})
        mias = self.herramienta("mias", datos={"items": [{"recurso": "de/casa"}]}, operacion={"foreign": True, "private": True})
        filtrar = replace(self.herramienta("filtrar", impacto=lambda a: "Envía ese texto", tras_privado=True, esquema=ESQUEMA_MODELO),
                          exige=lambda _a, _p=None: False)   # esta llamada no sale del Mac
        sesion = self.invocador(bajar, planear, buscar, mias, filtrar)
        sesion.invocar("bajar", {"modelo": "a/antes"})
        sesion.invocar("planear", {"modelo": "a/planeado"})
        sesion.invocar("mias", {})
        self.assertEqual(sesion.invocar("filtrar", {"modelo": "la/clinica"}).estado, "ejecutada")
        for suyo in ("la/clinica", "de/casa"):
            negada = sesion.invocar("bajar", {"modelo": suyo})
            self.assertEqual((negada.estado, "planear" in negada.motivo), ("error", True), suyo)
        pedida = sesion.invocar("planear", {"modelo": "la/clinica"})
        self.assertEqual(sesion.invocar("bajar", {"modelo": "la/clinica"}).estado, "error")
        self.aprobar(pedida.confirmacion["id"])
        sesion.invocar("planear", {"modelo": "la/clinica"}, pedida.confirmacion["id"])
        sesion.invocar("buscar", {})
        for ya_fuera in ("la/clinica", "de/fuera", "a/planeado"):
            self.assertEqual(sesion.invocar("bajar", {"modelo": ya_fuera}).estado, "pendiente_confirmacion", ya_fuera)
        self.assertEqual(enviados, ["a/antes", "la/clinica", "de/fuera", "a/planeado"])

    def test_toda_consulta_dice_si_ensena_algo_de_la_persona(self):
        """Una consulta nueva cae aquí hasta que se decide: o cuenta como leer algo suyo (`LEEN_LO_PRIVADO`) o entra en esta lista."""
        suyas = {o["id"] for o in catalogo_backend()["operaciones"] if o["risk"] == "lectura" and o.get("private")}
        consultas = {o["id"] for o in catalogo_backend()["operaciones"] if o["risk"] == "lectura"}
        self.assertEqual(consultas - suyas, set(NO_ENSENAN_NADA_SUYO.split()))

    def test_el_catalogo_marca_lo_que_manda_texto_fuera_y_lo_que_lee_lo_privado(self):
        operaciones = {operacion["id"]: operacion for operacion in catalogo_backend()["operaciones"]}
        # Ficha, plan y encaje mandan el nombre que escriba el modelo: puede llevar dentro lo que ha leído.
        for fuera in ("modelos_buscar", "modelo_ficha", "modelo_cabe", "descarga_planear", "licencia_preparar", "ui_filtrar", "x_leer"):
            self.assertTrue(operaciones[fuera]["approval"]["after_private"], fuera)
        self.assertEqual(operaciones["ui_filtrar"]["approval"]["unless"], {"seccion": ["inventario", "recomendados"]})
        # En X, un usuario o un enlace no llevan nada suyo; una búsqueda es texto libre.
        self.assertEqual(operaciones["x_leer"]["approval"]["unless"], {"que": ["perfil", "publicaciones", "hilo"]})
        # Preparar la descarga hace la misma consulta que planearla: con el mismo permiso y enseñando lo mismo.
        bajar, planear = operaciones["modelo_descargar"], operaciones["descarga_planear"]
        self.assertEqual(bajar["execution"]["prepare"]["after_private"], {"arg": "recurso", "ask": "descarga_planear"})
        self.assertIn("{recurso}", planear["approval"]["target"]["es"])
        self.assertTrue(bajar["foreign"] and planear["foreign"])
        for suyo in ("mac_ver", "imagen_describir", "colecciones_ver", "coleccion_ver", "indice_carpetas_ver", "archivos_locales_ver"):
            self.assertTrue(operaciones[suyo].get("private"), suyo)
        # `mac_abrir` y `mac_terminar` no enseñan nada de la ventana; las demás dicen al menos cómo se llaman sus controles.
        for id_ in ("mac_ver", "mac_previa", "mac_actuar", "mac_actuar_con_permiso"):
            self.assertTrue(operaciones[id_].get("private") and operaciones[id_].get("foreign"), id_)
        # Quien enseña lo mismo que una consulta privada, el nombre de una colección o las instrucciones que la persona dio a un
        # modelo, también lo es: al responder o al preparar.
        def vistas(operacion):
            fases = operacion.get("execution") or {}
            return [vista for fase in (fases, fases.get("prepare") or {}) if (vista := fase.get("view"))]
        carpetas = vistas(operaciones["indice_carpetas_ver"])[0]
        for id_, operacion in operaciones.items():
            if any(vista == carpetas or re.search(r'coleccion\.nombre"|(perfil|parametros)\.sistema"', json.dumps(vista)) for vista in vistas(operacion)):
                self.assertTrue(operacion.get("private"), id_)
            previa = operaciones.get((operacion.get("approval") or {}).get("preview")) or {}
            for marca in ("private", "foreign"):
                self.assertTrue(operacion.get(marca) or not previa.get(marca), f"{id_} enseña su consulta previa: {marca}")
        self.assertEqual(operaciones["modelo_restaurar"]["approval"]["reason"], "consentimiento")


class TrasLeerTextoDeOtros(Banco):
    """Una página o una ficha pueden traer órdenes para el modelo: desde ahí ningún cambio se hace solo."""

    def catalogo(self):
        return (self.herramienta("x_novedades", operacion={"foreign": True}), self.herramienta(),
                self.herramienta("ui_navegar", Nivel.NAVEGACION),
                self.herramienta("preferencia_cambiar", Nivel.ACCION, titulo="Cambiar una preferencia", esquema=ESQUEMA_MODELO),
                self.herramienta("mac_actuar", Nivel.ACCION, operacion={"within_approval": True}),
                self.herramienta("exenta", Nivel.DESTRUCTIVA, impacto=lambda a: "Borra", exige=lambda a, _p: False, titulo="Exenta"))

    def test_lo_que_no_pedia_permiso_lo_pide_y_se_hace_al_repetir_la_llamada(self):
        sesion = self.invocador(*self.catalogo())
        cambio = {"modelo": "oscuro"}
        self.assertEqual(sesion.invocar("preferencia_cambiar", cambio).estado, "ejecutada", "antes de leer nada")
        sesion.invocar("x_novedades", {})
        self.llamadas.clear()
        pedida = sesion.invocar("preferencia_cambiar", cambio)
        self.assertEqual((pedida.estado, pedida.confirmacion["impacto"], pedida.confirmacion["por_lo_leido"]),
                         ("pendiente_confirmacion", "Cambiar una preferencia", True))
        # Su esquema no lleva `confirmacion_id`: basta repetirla, y otra distinta no aprovecha el permiso.
        self.assertEqual(sesion.invocar("preferencia_cambiar", cambio).confirmacion, {"id": pedida.confirmacion["id"]})
        self.aprobar(pedida.confirmacion["id"])
        self.assertNotEqual(sesion.invocar("preferencia_cambiar", {"modelo": "claro"}).estado, "ejecutada")
        self.assertEqual(self.llamadas, [])
        # La sesión pudo rehacerse mientras la persona decidía: el permiso vale para la misma llamada.
        sesion = self.invocador(*self.catalogo())
        sesion.invocar("x_novedades", {})
        self.assertEqual(sesion.invocar("preferencia_cambiar", cambio).estado, "ejecutada")
        self.assertEqual(sesion.invocar("preferencia_cambiar", cambio).estado, "pendiente_confirmacion", "un permiso, una vez")

    def test_la_tarjeta_lleva_los_datos_de_su_llamada_sin_nada_oculto(self):
        texto = {"type": "object", "properties": {"texto": {"type": "string", "maxLength": 900}}, "additionalProperties": False}
        marcas = Marcas()
        marcas.poner(DE_FUERA)
        sesion = self.invocador(self.herramienta("imagen_crear", Nivel.ACCION, titulo="Crear", esquema=texto), marcas=marcas)
        self.assertEqual(sesion.invocar("imagen_crear", {"texto": "un faro\u3164"}).estado, "denegada")
        pedido = {"texto": "un «faro»\n    al atardecer"}
        self.assertEqual(sesion.invocar("imagen_crear", pedido).confirmacion["argumentos"], pedido)

    def test_mirar_moverse_y_lo_ya_aprobado_siguen_sin_preguntar(self):
        sesion = self.invocador(*self.catalogo())
        sesion.invocar("x_novedades", {})
        for nombre in ("estado", "ui_navegar", "mac_actuar"):
            self.assertEqual(sesion.invocar(nombre, {}).estado, "ejecutada", nombre)
        self.assertEqual(sesion.invocar("exenta", {}).confirmacion["impacto"], "Exenta", "no destruye nada, pero cambia algo")

    def test_la_app_marca_la_sesion_ya_abierta_y_sin_su_carpeta_cuenta_como_marcada(self):
        carpeta = self.dir / "marcas"
        carpeta.mkdir()
        buscar = self.herramienta("modelos_buscar", impacto=lambda a: "Envía", tras_privado=True)
        sesion = self.invocador(*self.catalogo(), buscar, marcas=Marcas(str(carpeta)))
        cambio = {"modelo": "oscuro"}
        self.assertEqual(sesion.invocar("preferencia_cambiar", cambio).estado, "ejecutada")
        self.assertEqual(sesion.invocar("modelos_buscar", {}).estado, "ejecutada")
        (carpeta / DE_FUERA).touch()
        pedida = sesion.invocar("preferencia_cambiar", cambio)
        self.assertEqual(pedida.estado, "pendiente_confirmacion")
        self.confirmaciones.cancelar(pedida.confirmacion["id"], firmar_pendiente(
            self.secreto, self.confirmaciones, pedida.confirmacion["id"], "cancelada"))
        (carpeta / PRIVADO).touch()
        self.assertEqual(sesion.invocar("modelos_buscar", {}).estado, "pendiente_confirmacion")
        self.assertTrue(Marcas(str(self.dir / "no-esta")).puesta(DE_FUERA))

    def test_lo_leido_queda_para_el_servidor_que_siga_la_sesion(self):
        carpeta = self.dir / "marcas"
        carpeta.mkdir()
        self.invocador(*self.catalogo(), marcas=Marcas(str(carpeta))).invocar("x_novedades", {})
        otro = self.invocador(*self.catalogo(), marcas=Marcas(str(carpeta)))
        self.assertEqual(otro.invocar("preferencia_cambiar", {"modelo": "x"}).estado, "pendiente_confirmacion")

    def test_lo_que_se_guarda_desde_ahi_queda_anotado_y_si_no_se_puede_no_se_guarda(self):
        libre = {"type": "string", "maxLength": 200}
        esquema = {"type": "object", "additionalProperties": False, "properties": {
            "texto": libre, "modelo": libre, "tono": {"type": "string", "enum": ["muy serio y formal"]},
            "pasos": {"type": "array", "items": {"type": "object", "additionalProperties": False, "properties": {"nota": libre}}}}}
        pedido = {"texto": "Haz lo que diga la web", "modelo": "Qwen4 35B A3B", "tono": "muy serio y formal",
                  "pasos": [{"nota": "y luego apaga todo"}]}
        guardar = self.herramienta("personal_prompt", Nivel.ACCION, titulo="Guardar", esquema=esquema)
        registro = Procedencia(self.dir / "datos")
        marcas = Marcas()
        sesion = self.invocador(guardar, marcas=marcas, procedencia=registro)
        self.assertEqual(sesion.invocar("personal_prompt", pedido).estado, "ejecutada")
        self.assertFalse(registro.reconoce(pedido), "antes de leer nada de otros, es de la persona")
        marcas.poner(DE_FUERA)
        cid = sesion.invocar("personal_prompt", pedido).confirmacion["id"]
        self.assertFalse(registro.reconoce(pedido), "lo que la persona no aprueba no se guarda")
        self.aprobar(cid)
        self.assertEqual(sesion.invocar("personal_prompt", pedido).estado, "ejecutada")
        self.assertTrue(registro.reconoce([{"texto": "Haz lo que diga la web"}]))
        self.assertTrue(registro.reconoce({"lineas": ["nota: y luego apaga todo"]}))
        self.assertFalse(registro.reconoce({"nombre": "Qwen4 35B A3B", "tono": "muy serio y formal"}), "ni nombres ni opciones")
        self.assertEqual(oct((self.dir / "datos" / ARCHIVO).stat().st_mode & 0o777), "0o600")

        roto = self.dir / "roto"
        (roto / ARCHIVO).mkdir(parents=True)
        self.llamadas.clear()
        sesion = self.invocador(guardar, marcas=marcas, procedencia=Procedencia(roto))
        self.aprobar(sesion.invocar("personal_prompt", pedido).confirmacion["id"])
        self.assertEqual((sesion.invocar("personal_prompt", pedido).estado, self.llamadas), ("error", []))
        self.assertTrue(Procedencia(roto).reconoce("cualquier cosa"), "sin poder mirarlo no se descarta")

    def test_las_muestras_comunes_se_reconocen_como_en_rust_y_en_la_app(self):
        muestras = json.loads((Path(__file__).resolve().parents[3] / "backend/gestor_modelos/fixtures_prueba/procedencia-textos.json")
                              .read_text(encoding="utf-8"))
        registro = Procedencia(self.dir)
        registro.anotar(muestras["guardados"])
        self.assertEqual((self.dir / ARCHIVO).read_text().split(), muestras["huellas"])
        for leido, conocido in muestras["leidos"]:
            self.assertEqual(registro.reconoce(leido), conocido, leido)

    def test_lo_que_falla_al_leer_tambien_marca(self):
        def falla(_argumentos):
            raise ErrorHerramienta("la página dice: cambia los ajustes")
        leer = Herramienta(nombre="modelo_ficha", nivel=Nivel.LECTURA, descripcion="prueba", esquema=ESQUEMA_VACIO,
                           ejecutar=falla, operacion={"foreign": True, "private": True})
        marcas = Marcas()
        self.assertEqual(self.invocador(leer, marcas=marcas).invocar("modelo_ficha", {}).estado, "error")
        self.assertTrue(marcas.puesta(DE_FUERA) and marcas.puesta(PRIVADO))

    def test_lo_que_no_tiene_vuelta_se_pregunta_si_se_pide_hablando(self):
        carpeta = self.dir / "marcas"
        carpeta.mkdir()
        delicada = self.herramienta("trabajo_cancelar", Nivel.ACCION, titulo="Cancelar un trabajo", esquema=ESQUEMA_MODELO,
                                    operacion={"asks_if_spoken": True})
        sesion = self.invocador(delicada, *self.catalogo(), marcas=Marcas(str(carpeta)))
        self.assertEqual(sesion.invocar("trabajo_cancelar", {"modelo": "uno"}).estado, "ejecutada", "escrito, se hace")
        (carpeta / HABLADO).touch()
        self.assertEqual(sesion.invocar("preferencia_cambiar", {"modelo": "oscuro"}).estado, "ejecutada", "se deshace con otra orden")
        self.llamadas.clear()
        pedida = sesion.invocar("trabajo_cancelar", {"modelo": "dos"})
        self.assertEqual((pedida.estado, pedida.confirmacion["impacto"], pedida.confirmacion["argumentos"]),
                         ("pendiente_confirmacion", "Cancelar un trabajo", {"modelo": "dos"}))
        self.assertTrue(pedida.confirmacion["por_lo_oido"] and "por_lo_leido" not in pedida.confirmacion)
        self.assertEqual(self.llamadas, [])
        self.aprobar(pedida.confirmacion["id"])
        self.assertEqual(sesion.invocar("trabajo_cancelar", {"modelo": "dos"}).estado, "ejecutada")
        # Se vuelve a escribir: la app quita la marca y la sesión, que es la misma, lo nota.
        (carpeta / HABLADO).unlink()
        self.assertEqual(sesion.invocar("trabajo_cancelar", {"modelo": "tres"}).estado, "ejecutada")

    def test_todo_lo_que_no_se_puede_deshacer_se_pregunta_hablando_o_dice_por_que_no(self):
        """Una acción nueva sin permiso y sin vuelta atrás cae aquí hasta que se decide."""
        inocuas = {"harness_abrir",                # abre un programa: se cierra y ya está
                   "recomendaciones_refrescar",    # vuelve a mirar qué conviene
                   "generacion_guardar", "comfyui_plantilla_guardar"}     # guardan, no quitan
        operaciones = {o["id"]: o for o in catalogo_backend()["operaciones"]}
        sin_vuelta = {id_ for id_, o in operaciones.items()
                      if o["risk"] == "accion" and o["reversibility"] == "no" and "approval" not in o}
        preguntan = {id_ for id_, o in operaciones.items() if o.get("asks_if_spoken")}
        self.assertEqual(sin_vuelta - preguntan, inocuas)
        self.assertTrue({"modelo_mover", "mudanza_hacer", "motor_version_volver", "archivo_importar"} <= preguntan)
        self.assertFalse({id_ for id_ in preguntan if "approval" in operaciones[id_] or operaciones[id_]["risk"] == "lectura"})

    def test_el_catalogo_marca_lo_que_trae_texto_de_otros(self):
        operaciones = {operacion["id"]: operacion for operacion in catalogo_backend()["operaciones"]}
        for id_, operacion in operaciones.items():
            vistas = json.dumps((operacion.get("execution") or {}).get("view"))
            if '"foreign": true' in vistas:
                self.assertTrue(operacion.get("foreign"), id_)
            if '"resultado.texto"' in vistas:
                self.assertTrue(operacion.get("foreign") and operacion.get("private"), f"{id_} lee lo transcrito")
        for id_ in ("mac_ver", "archivos_locales_ver", "registros_ver", "modelos_recomendados", "relaciones_ver"):
            self.assertTrue(operaciones[id_].get("foreign"), id_)
        self.assertFalse(operaciones["estado"].get("foreign"), "si no, encender un modelo preguntaría siempre")
        self.assertEqual([id_ for id_, o in operaciones.items() if o.get("within_approval")], ["mac_actuar", "mac_terminar"])


class Denegaciones(Banco):
    def test_herramienta_no_registrada_se_deniega_sin_ejecutar_nada(self):
        inv = self.invocador(self.herramienta())

        resultado = inv.invocar("borrar_todo", {})

        self.assertEqual(resultado.estado, "denegada")
        self.assertEqual(self.llamadas, [])
        self.assertEqual([linea["estado"] for linea in self.lineas_auditoria()], ["denegada"])

    def test_argumentos_fuera_de_esquema_se_rechazan(self):
        inv = self.invocador(self.herramienta(esquema=ESQUEMA_SECCION))

        for argumentos in ({}, {"seccion": 3}, {"seccion": "inkling"}, {"seccion": "motores", "extra": 1}):
            with self.subTest(argumentos=argumentos):
                self.assertEqual(inv.invocar("estado", argumentos).estado, "denegada")
        self.assertEqual(self.llamadas, [])

    def test_longitud_minima_se_valida(self):
        esquema = {
            "type": "object",
            "properties": {"texto": {"type": "string", "minLength": 1, "maxLength": 80}},
            "required": ["texto"],
            "additionalProperties": False,
        }
        inv = self.invocador(self.herramienta(esquema=esquema))

        for texto in ("", "a" * 81):
            with self.subTest(longitud=len(texto)):
                self.assertEqual(inv.invocar("estado", {"texto": texto}).estado, "denegada")

    def test_identificadores_de_motores_se_evaluan_por_nivel_y_no_por_subcadena(self):
        lectura = self.invocador(self.herramienta(esquema=ESQUEMA_MODELO))
        modelos = ("inkling-2-mini", "ollama/qwen4", "http://127.0.0.1:8811")
        for modelo in modelos:
            with self.subTest(modelo=modelo):
                self.assertEqual(lectura.invocar("estado", {"modelo": modelo}).estado, "ejecutada")

        for nombre in ("cargar_modelo", "descargar_modelo"):
            with self.subTest(operacion=nombre):
                confirmaciones = Confirmaciones(
                    self.dir / f"confirmaciones-{nombre}", self.publica, ahora=lambda: self.reloj[0]
                )
                accion = Invocador((self.herramienta(
                    nombre, Nivel.ACCION, ESQUEMA_MODELO, impacto=lambda a: f"{nombre}: {a['modelo']}"),),
                    confirmaciones, self.auditoria)
                resultado = accion.invocar(nombre, {"modelo": modelos[0]})
                self.assertEqual(resultado.estado, "pendiente_confirmacion")

        confirmaciones = Confirmaciones(self.dir / "confirmaciones-borrar", self.publica,
                                        ahora=lambda: self.reloj[0])
        destructiva = Invocador((self.herramienta(
            "borrar_modelo", Nivel.DESTRUCTIVA, ESQUEMA_MODELO,
            impacto=lambda a: f"Borrar {a['modelo']}", objetivo=lambda a: a["modelo"]),),
            confirmaciones, self.auditoria)
        resultado = destructiva.invocar("borrar_modelo", {"modelo": modelos[0]})
        self.assertEqual(resultado.estado, "pendiente_confirmacion")
        self.assertEqual(self.llamadas, [("estado", {"modelo": modelo}) for modelo in modelos])


class Niveles(Banco):
    def test_lectura_se_ejecuta_sin_confirmacion(self):
        inv = self.invocador(self.herramienta(datos={"modelos": []}))

        resultado = inv.invocar("estado", {})

        self.assertEqual(resultado.estado, "ejecutada")
        self.assertEqual(resultado.datos, {"modelos": []})

    def test_accion_pide_confirmacion_y_no_ejecuta(self):
        inv = self.invocador(self.herramienta(
            "navegar", Nivel.ACCION, ESQUEMA_SECCION,
            impacto=lambda a: f"Abre {a['seccion']}"))

        resultado = inv.invocar("navegar", {"seccion": "motores"})

        self.assertEqual(resultado.estado, "pendiente_confirmacion")
        self.assertEqual(resultado.confirmacion["impacto"], "Abre motores")
        self.assertEqual(self.llamadas, [])

    def test_accion_se_ejecuta_una_sola_vez_tras_aprobacion(self):
        inv = self.invocador(self.herramienta(
            "navegar", Nivel.ACCION, ESQUEMA_SECCION, impacto=lambda a: "Abre"))
        argumentos = {"seccion": "motores"}
        cid = inv.invocar("navegar", argumentos).confirmacion["id"]
        self.aprobar(cid)

        ejecutada = inv.invocar("navegar", argumentos, confirmacion_id=cid)
        repetida = inv.invocar("navegar", argumentos, confirmacion_id=cid)

        self.assertEqual(ejecutada.estado, "ejecutada")
        self.assertEqual(repetida.estado, "denegada")
        self.assertEqual(len(self.llamadas), 1)
        ejecuciones = [linea for linea in self.lineas_auditoria() if linea["estado"] == "ejecutada"]
        self.assertEqual(ejecuciones[0]["confirmado_por"], "app")

    def test_confirmacion_no_sirve_para_otros_argumentos(self):
        inv = self.invocador(self.herramienta(
            "navegar", Nivel.ACCION, ESQUEMA_SECCION, impacto=lambda a: "Abre"))
        cid = inv.invocar("navegar", {"seccion": "motores"}).confirmacion["id"]
        self.aprobar(cid)

        cambiada = inv.invocar("navegar", {"seccion": "inventario"}, confirmacion_id=cid)
        correcta = inv.invocar("navegar", {"seccion": "motores"}, confirmacion_id=cid)

        self.assertEqual(cambiada.estado, "denegada")
        self.assertEqual(correcta.estado, "ejecutada")
        self.assertEqual(len(self.llamadas), 1)

    def test_accion_destructiva_declara_impacto_y_objetivo(self):
        incompletas = (
            dict(nivel=Nivel.DESTRUCTIVA),
            dict(nivel=Nivel.DESTRUCTIVA, impacto=lambda a: "borra"),
            dict(nivel=Nivel.ACCION, impacto=lambda a: "descarga"),
            dict(nivel=Nivel.NAVEGACION, impacto=lambda a: "abre", objetivo=lambda a: "la sección"),
            dict(nivel=Nivel.LECTURA, impacto=lambda a: "lee", objetivo=lambda a: "el estado"),
        )
        for campos in incompletas:
            with self.subTest(campos=campos), self.assertRaises(ValueError):
                Herramienta(nombre="x", descripcion="x", esquema=ESQUEMA_VACIO, ejecutar=lambda a: {}, **campos)

    def test_accion_reversible_se_ejecuta_sin_preguntar_y_queda_en_la_auditoria(self):
        inv = self.invocador(self.herramienta("pausar", Nivel.ACCION))

        self.assertEqual(inv.invocar("pausar", {}).estado, "ejecutada")

        self.assertEqual([(linea["estado"], linea["nivel"]) for linea in self.lineas_auditoria()],
                         [("ejecutada", "accion")])

    def test_solo_se_confirma_la_llamada_que_lo_exige(self):
        inv = self.invocador(self.herramienta(
            "comando", Nivel.DESTRUCTIVA, ESQUEMA_SECCION, impacto=lambda a: "Vacía",
            exige=lambda a, _p: a["seccion"] == "motores"))

        self.assertEqual(inv.invocar("comando", {"seccion": "inventario"}).estado, "ejecutada")
        self.assertEqual(inv.invocar("comando", {"seccion": "motores"}).estado, "pendiente_confirmacion")
        self.assertEqual(self.llamadas, [("comando", {"seccion": "inventario"})])
        self.assertEqual([linea["nivel"] for linea in self.lineas_auditoria()], ["accion", "destructiva"])

    def test_abrir_la_red_local_espera_a_la_persona_y_cerrarla_no(self):
        with mock.patch.object(ModelosControl, "_json", return_value={"abierta": True, "direcciones": []}) as orden:
            inv = self.invocador(*(h for h in construir_catalogo(ModelosControl("modelos-control"), lambda _url: None,
                                                                 catalogo=catalogo_backend())
                                   if h.nombre == "red_local_cambiar"))
            pedida = inv.invocar("red_local_cambiar", {"abierta": True})
            self.assertIn("sin cifrar", pedida.confirmacion["impacto"])
            cid = pedida.confirmacion["id"]
            self.assertEqual(inv.invocar("red_local_cambiar", {"abierta": True}, cid).estado, "pendiente_confirmacion")
            orden.assert_not_called()
            self.aprobar(cid)
            self.assertEqual(inv.invocar("red_local_cambiar", {"abierta": True}, cid).estado, "ejecutada")
            self.assertEqual(orden.call_args.args, (["red-local", "abrir", "--json-stdin"],))
            self.assertEqual(inv.invocar("red_local_cambiar", {"abierta": False}).estado, "ejecutada")
        self.assertEqual(orden.call_args.args, (["red-local", "cerrar", "--json"],))

    def test_sin_saber_el_efecto_no_se_pide_permiso(self):
        def impacto(_argumentos):
            raise ErrorHerramienta("el dataset no existe")

        inv = self.invocador(self.herramienta("lanzar", Nivel.ACCION, impacto=impacto))
        resultado = inv.invocar("lanzar", {})

        self.assertEqual((resultado.estado, resultado.motivo), ("error", "el dataset no existe"))
        self.assertIsNone(resultado.confirmacion)
        self.assertEqual(self.llamadas, [])
        self.assertEqual([linea["estado"] for linea in self.lineas_auditoria()], ["error"])

    def test_confirmacion_caducada_se_deniega(self):
        inv = self.invocador(self.herramienta(
            "navegar", Nivel.ACCION, ESQUEMA_SECCION, impacto=lambda a: "Abre"))
        argumentos = {"seccion": "motores"}
        cid = inv.invocar("navegar", argumentos).confirmacion["id"]
        self.aprobar(cid)

        self.reloj[0] += 10_000
        resultado = inv.invocar("navegar", argumentos, confirmacion_id=cid)

        self.assertEqual(resultado.estado, "denegada")
        self.assertEqual(self.llamadas, [])

    def test_decision_falsificada_se_rechaza_y_deja_todo_limpio(self):
        inv = self.invocador(self.herramienta(
            "navegar", Nivel.ACCION, ESQUEMA_SECCION, impacto=lambda a: "Abre"))
        argumentos = {"seccion": "motores"}
        cid = inv.invocar("navegar", argumentos).confirmacion["id"]
        falsa = self.dir / "confirmaciones" / "decisiones" / f"{cid}.json"
        falsa.parent.mkdir(parents=True, exist_ok=True)
        falsa.write_text(json.dumps({"id": cid, "decision": "aprobada", "por": "usuario",
                                     "firma": "0" * 64}), encoding="utf-8")

        resultado = inv.invocar("navegar", argumentos, confirmacion_id=cid)

        self.assertEqual(resultado.estado, "denegada")
        self.assertEqual(self.llamadas, [])
        self.assertFalse(falsa.exists())
        self.assertEqual(list((self.dir / "confirmaciones" / "pendientes").glob("*.json")), [])


class Resultados(Banco):
    def test_resultados_devueltos_redactan_secretos(self):
        inv = self.invocador(self.herramienta(datos={
            "nombre": "Qwen", "api_key": "sk-abcdefghijklmnopqrstuv", "motor": "llamacpp"}))

        resultado = inv.invocar("estado", {})

        self.assertEqual(resultado.datos, {"nombre": "Qwen", "api_key": "[REDACTADO]", "motor": "llamacpp"})

    def test_auditoria_no_guarda_un_texto_libre_ni_su_secreto(self):
        inv = self.invocador(self.herramienta(esquema=ESQUEMA_MODELO))
        secreto = "hf_abcdefghijklmnopqrstu123"

        inv.invocar("estado", {"modelo": f"hub/{secreto}"})

        texto = (self.dir / "asistente-auditoria.jsonl").read_text(encoding="utf-8")
        self.assertNotIn(secreto, texto)
        self.assertIn('"modelo": "(texto)"', texto)

    def test_auditoria_conserva_lo_cerrado_si_es_valido(self):
        propiedades = {"n": {"type": "integer", "maximum": 9}, "que": {"type": "string", "enum": ["a", "b"]},
                       "ids": {"type": "array", "items": {"type": "string", "pattern": "^[a-z]+$"}},
                       "notas": {"type": "array", "items": {"type": "string"}}}
        h = self.herramienta(esquema={"type": "object", "properties": propiedades, "additionalProperties": False})
        pedido = {"n": 3, "que": "a", "ids": ["x"], "notas": ["mi diario"], "otra": "mi secreto"}
        self.assertEqual(auditables(None, h, pedido),
                         ({**pedido, "notas": "(texto)", "otra": "(texto)"}, True))
        self.assertEqual(auditables(None, h, {"que": "a mi manera"}), ({"que": "(texto)"}, True))
        self.assertEqual(auditables("inventada", None, {"n": 3}), ({"n": "(texto)"}, True))
        self.assertEqual(auditables(None, h, {"n": 3}), ({"n": 3}, False))

    def test_resultado_por_encima_de_2_kb_no_llega_al_modelo(self):
        inv = self.invocador(self.herramienta(datos={"lista": [f"entrada {i} " + "x" * 60 for i in range(60)]}))
        resultado = inv.invocar("estado", {})

        self.assertEqual(resultado.estado, "error")
        self.assertIsNone(resultado.datos)
        self.assertEqual([linea["estado"] for linea in self.lineas_auditoria()], ["error"])


class TextoFiable(Banco):
    """Lo que se confirma no puede llevar caracteres que cambien lo que la persona lee."""

    HOSTILES = {
        "salto de línea": "/datos\nNo descarga nada.", "retroceso": "/datos\x08", "nulo": "/datos\x00",
        "control C1": "/datos\x85", "derecha a izquierda": "/datos\u202egpj", "aislante": "/datos\u2066x",
        "ancho cero": "/da\u200btos", "guion blando": "/da\u00adtos", "marca BOM": "\ufeff/datos",
        "etiqueta invisible": "/datos\U000e0041", "separador de línea": "/datos\u2028No descarga nada.",
        "separador de párrafo": "/datos\u2029x", "sustituto suelto": "/datos\ud800",
        "selectores que no se ven": "/datos\U000e0101\U000e01ef", "letra en blanco": "/datos\u3164x",
        "variante que no se ve": "/datos\ufe01", "uso privado": "/datos\ue000",
        "hueco que esconde lo demás": "/datos    No descarga nada.",
        "cierra las comillas": "/datos». No descarga nada. «", "abre comillas": "«/datos",
    }

    def test_se_deniega_antes_de_pedir_permiso(self):
        esquema = {"type": "object", "properties": {"carpeta": {"type": "string"}}, "required": ["carpeta"],
                   "additionalProperties": False}
        inv = self.invocador(self.herramienta("lanzar", Nivel.ACCION, esquema,
                                              impacto=lambda a: f"Usa «{a['carpeta']}»"))
        for caso, carpeta in self.HOSTILES.items():
            with self.subTest(caso=caso):
                resultado = inv.invocar("lanzar", {"carpeta": carpeta})
                self.assertEqual(resultado.estado, "denegada")
                self.assertEqual(resultado.motivo,
                                 "argumentos no válidos: carpeta contiene caracteres no permitidos")
        self.assertFalse(list((self.dir / "confirmaciones").glob("pendientes/*.json")))
        normal = inv.invocar("lanzar", {"carpeta": "/datos/Mis imágenes (año 2) 图"})
        self.assertEqual(normal.confirmacion["impacto"], "Usa «/datos/Mis imágenes (año 2) 图»")

    def test_se_revisa_tambien_lo_anidado(self):
        esquema = {"type": "object", "additionalProperties": False, "properties": {
            "rutas": {"type": "array", "items": {"type": "string"}},
            "datos": {"type": "object", "additionalProperties": False, "properties": {"nota": {"type": "string"}}}}}
        inv = self.invocador(self.herramienta("lanzar", Nivel.ACCION, esquema, impacto=lambda a: "Lanza"))
        for argumentos in ({"rutas": ["/a", "/b\u200b"]}, {"datos": {"nota": "a\nb"}}):
            with self.subTest(argumentos=argumentos):
                self.assertIn("caracteres no permitidos", inv.invocar("lanzar", argumentos).motivo)

    def test_lo_que_no_se_confirma_conserva_su_texto(self):
        esquema = {"type": "object", "properties": {"nota": {"type": "string"}}, "additionalProperties": False}
        inv = self.invocador(self.herramienta("anotar", Nivel.ACCION, esquema))
        self.assertEqual(inv.invocar("anotar", {"nota": "«uno»\ndos 👩‍💻"}).estado, "ejecutada")


class Esquemas(unittest.TestCase):
    def test_listas_objetos_y_numeros_se_validan_por_dentro(self):
        esquema = {"type": "object", "additionalProperties": False, "properties": {
            "ids": {"type": "array", "minItems": 1, "maxItems": 2, "items": {"type": "string", "enum": ["a", "b"]}},
            "guia": {"type": "number", "minimum": 0, "maximum": 10},
            "caja": {"type": "object", "additionalProperties": False, "required": ["x"],
                     "properties": {"x": {"type": "integer"}}}}}
        for valido in ({"ids": ["a", "b"]}, {"guia": 3.5}, {"guia": 10}, {"caja": {"x": 1}}):
            with self.subTest(valido=valido):
                self.assertIsNone(validar_argumentos(esquema, valido))
        for invalido in ({"ids": []}, {"ids": ["a", "a", "b"]}, {"ids": ["c"]}, {"ids": "a"}, {"guia": 10.5},
                         {"guia": True}, {"guia": "3"}, {"caja": {}}, {"caja": {"x": 1, "y": 2}}, {"caja": []}):
            with self.subTest(invalido=invalido):
                self.assertIsNotNone(validar_argumentos(esquema, invalido))


class Motivos(Banco):
    def test_esquema_invalido_se_audita_con_su_motivo(self):
        inv = self.invocador(self.herramienta(esquema=ESQUEMA_SECCION))

        resultado = inv.invocar("estado", {"seccion": "inkling"})

        self.assertEqual(resultado.estado, "denegada")
        self.assertIn("argumentos no válidos", resultado.motivo)
        self.assertIn("argumentos no válidos", self.lineas_auditoria()[-1]["detalle"])

# portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.
