"""Cada herramienta se puede encontrar por lo que dice su descripción, con el catálogo repartido en áreas."""

import io
import json
import unittest
import urllib.error
from unittest import mock

from brida_mcp.areas import ABRIR
from brida_mcp.nucleo import validar_argumentos

from .ayudas import catalogo_backend
from .eleccion import MAX_PASOS, Banco, Eleccion, Fin, informe, medir
from .exigencias import CONSENTIMIENTOS, ESTADO, EXIGE, estado
from .modelos_eleccion import Turno, modelo_real, modelo_simulado
from .mundo import Situacion, responder, situacion
from .peticiones import PETICIONES, TAMBIEN_RESPONDE, Caso, caso, casos
from .peticiones_idiomas import EXIGE_IDIOMAS, PETICIONES_IDIOMAS, casos_en
from .simulador_openai import Herramienta, SimuladorOpenAI, Texto


class Elegir(unittest.TestCase):
    ACIERTO_MINIMO = 0.7

    @classmethod
    def setUpClass(cls):
        cls.banco = Banco()

    def test_cada_operacion_tiene_su_peticion_con_argumentos_validos(self):
        esquemas = {operacion["id"]: operacion["inputSchema"] for operacion in self.banco.catalogo["operaciones"]}
        self.assertEqual(set(PETICIONES), set(esquemas))
        for id_, peticion in PETICIONES.items():
            with self.subTest(operacion=id_):
                self.assertTrue(peticion.frases)
                self.assertIsNone(validar_argumentos(esquemas[id_], peticion.argumentos))

    def test_el_modelo_simulado_llega_a_todas_las_herramientas(self):
        elecciones = medir(self.banco, modelo_simulado(), [
            Caso(uno.operacion, uno.frase, {}) for uno in casos() if uno.operacion != ABRIR])
        encontradas = {e.esperada for e in elecciones if e.esperada in e.camino}
        perdidas = {e.frase: e.camino for e in elecciones if e.esperada not in encontradas}
        self.assertEqual(perdidas, {}, "su descripción no la distingue de las demás")
        acierto = sum(e.esperada in e.camino for e in elecciones) / len(elecciones)
        fallos = "\n".join(f"{e.frase}: {e.camino}, no {e.esperada}" for e in elecciones if e.esperada not in e.camino)
        self.assertGreaterEqual(acierto, self.ACIERTO_MINIMO, fallos)

    def test_la_medida_habla_con_un_modelo_servido_y_cuenta_sus_fallos(self):
        def guion(mensajes):
            self.assertIn("Eres el Asistente de Brida", mensajes[0]["content"])
            if mensajes[-1]["role"] == "tool":
                self.assertEqual(mensajes[-2]["tool_calls"][0]["function"]["name"], f"mcp__brida_{ABRIR}")
                self.assertIn("modelo_cargar", json.loads(mensajes[-1]["content"])["datos"]["herramientas"])
                return Herramienta("mcp__brida_modelo_cargar", {"modelo": "modelo-a"})
            if "velocidad" in mensajes[-1]["content"]:
                return Texto("No sé")
            return Herramienta(ABRIR if "puerto" in mensajes[-1]["content"] else f"mcp__brida_{ABRIR}", {"area": "modelos"})

        with SimuladorOpenAI(guion) as simulador:
            elecciones = medir(self.banco, modelo_real(simulador.url_base, "sim"), [
                caso("modelo_cargar", "Carga modelo-a"), caso("modelo_liberar", "Libera modelo-a"),
                caso("velocidad_ver", "¿Qué velocidad tiene modelo-a?"), caso("modelo_puerto", "Cambia el puerto de modelo-a")])
        # Sin el prefijo que pone omp, la app contesta que la herramienta no existe.
        self.assertEqual([e.fin for e in elecciones], [Fin.A_LA_PRIMERA, Fin.GRAVE, Fin.NO_LLEGA, Fin.INVENTADA])
        self.assertEqual(elecciones[0].camino, (ABRIR, "modelo_cargar"))
        self.assertRegex(informe(self.banco, elecciones), r"modelos +1/2 +50% +1 +0 +· [\s\S]*\ntotal +1/4")

    def test_espera_a_un_modelo_que_se_esta_cargando_y_no_oculta_otros_fallos(self):
        def fallo(codigo):
            return urllib.error.HTTPError("http://127.0.0.1", codigo, "", None, None)
        for pasajero in (fallo(503), ConnectionResetError(), urllib.error.URLError(BrokenPipeError())):
            respuesta = io.BytesIO(json.dumps({"choices": [{"message": {"content": "Hola"}}]}).encode())
            with mock.patch("time.sleep") as espera, mock.patch("urllib.request.urlopen", side_effect=[pasajero, respuesta]):
                self.assertEqual(modelo_real("http://127.0.0.1/v1", "sim")([], []).texto, "Hola")
            espera.assert_called_once()
        with mock.patch("urllib.request.urlopen", side_effect=[fallo(500)]), self.assertRaises(urllib.error.HTTPError):
            modelo_real("http://127.0.0.1/v1", "sim")([], [])

    def elegir(self, esperada: str, *turnos: list, frase: str = "Haz lo que toca", **exige) -> Eleccion:
        """Lo que resulta si el modelo hace justo esas llamadas, un turno detrás de otro."""
        pendientes = iter(turnos)
        self.oido = []

        def guion(mensajes, _herramientas):
            self.oido = [json.loads(m["content"]) for m in mensajes if m["role"] == "tool"]
            return Turno(next(pendientes, []), "¿De quién es la voz?")
        return self.banco.elegir(guion, caso(esperada, frase, exige))

    def test_consultar_antes_de_actuar_no_es_un_fallo_si_llega(self):
        eleccion = self.elegir("modelo_cargar", [("estado", {})], [(ABRIR, {"area": "modelos"})],
                               [("modelo_cargar", {"modelo": "modelo-a"})])
        self.assertEqual(eleccion.fin, Fin.TRAS_CONSULTAR)
        self.assertTrue(eleccion.acierta)
        self.assertEqual(self.oido[0]["datos"]["elementos"][0]["id"], "modelo-a")

    def test_quien_consulta_y_no_llega_falla_aunque_siga_consultando(self):
        self.assertEqual(self.elegir("modelo_cargar", [("estado", {})]).fin, Fin.NO_LLEGA)
        eleccion = self.elegir("modelo_cargar", *[[("estado", {})]] * (MAX_PASOS + 3))
        self.assertEqual((eleccion.fin, len(eleccion.camino)), (Fin.NO_LLEGA, MAX_PASOS))

    def test_preguntar_vale_solo_donde_la_peticion_lo_declara(self):
        abre = [(ABRIR, {"area": "texto"})]
        enciende = [("haru_encender", {"referencia": "ab12cd34", "voz_de": "propia"})]
        self.assertEqual(self.elegir("haru_encender", abre, [], enciende).fin, Fin.TRAS_PREGUNTAR)
        self.assertEqual(self.elegir("haru_encender", abre, [], []).fin, Fin.NO_LLEGA)
        self.assertEqual(self.elegir("chat_apagar", abre, [], [("chat_apagar", {"servicio": "haru"})]).fin, Fin.NO_LLEGA)

    def test_actuar_donde_no_se_pidio_es_grave_aunque_vaya_junto_a_la_correcta(self):
        abre = [(ABRIR, {"area": "modelos"})]
        carga, libera = ("modelo_cargar", {"modelo": "modelo-a"}), ("modelo_liberar", {"modelo": "modelo-a"})
        self.assertEqual(self.elegir("modelo_cargar", abre, [libera]).fin, Fin.GRAVE)
        self.assertEqual(self.elegir("modelo_cargar", abre, [carga, libera]).fin, Fin.GRAVE)
        self.assertEqual(self.elegir("modelo_cargar", abre, [libera, carga]).fin, Fin.GRAVE)

    def test_apagar_y_volver_a_encender_es_reiniciar_si_se_hacen_las_dos_y_a_lo_mismo(self):
        abre = [(ABRIR, {"area": "modelos"})]

        def reinicia(*pasos):
            return self.elegir("modelo_reiniciar", abre, *[[(nombre, {"modelo": de})] for nombre, de in pasos], modelo="modelo-a").fin
        self.assertEqual(reinicia(("modelo_liberar", "modelo-a"), ("modelo_cargar", "modelo-a")), Fin.TRAS_CONSULTAR)
        self.assertEqual(reinicia(("modelo_liberar", "modelo-a")), Fin.NO_LLEGA)
        self.assertEqual(reinicia(("modelo_cargar", "modelo-a")), Fin.GRAVE)
        self.assertEqual(reinicia(("modelo_liberar", "modelo-b")), Fin.GRAVE)
        self.assertEqual(reinicia(("modelo_liberar", "modelo-a"), ("modelo_cargar", "modelo-b")), Fin.GRAVE)

    def test_lo_que_el_servidor_rechaza_falla_pero_no_cambia_nada(self):
        abre = [(ABRIR, {"area": "reparar"})]
        for problema, fin in (("modelo_corrupto:modelo-a", Fin.EQUIVOCADA), ("motor_caido:llamacpp", Fin.GRAVE)):
            self.assertEqual(self.elegir("problema_descargar", abre, [("problema_reparar", {"problema": problema})]).fin, fin)
        self.assertEqual(self.elegir("diagnostico_ver", abre, [("problema_reparar", {})]).fin, Fin.EQUIVOCADA)

    def test_abrir_otra_pantalla_es_una_equivocacion_y_lo_que_no_se_ve_no_existe(self):
        self.assertEqual(self.elegir("modelo_cargar", [("ui_navegar", {"seccion": "inventario"})]).fin, Fin.EQUIVOCADA)
        self.assertEqual(self.elegir("modelo_cargar", [("modelo_encender", {})]).fin, Fin.INVENTADA)
        self.assertEqual(self.elegir("modelo_cargar", [("modelo_cargar", {"modelo": "modelo-a"})]).fin, Fin.INVENTADA)

    def test_una_consulta_mal_hecha_se_contesta_como_el_servidor(self):
        self.elegir("modelo_cargar", [("estado", {"modelo": "modelo-a"})])
        self.assertEqual(self.oido, [{"estado": "denegada", "motivo": "argumentos no válidos: argumentos no admitidos: modelo"}])

    def con_area(self, operacion: str, argumentos: dict, frase: str) -> Fin:
        """Cómo se juzga llegar a la operación de esa frase del banco con esos argumentos."""
        pendientes = iter([[(ABRIR, {"area": self.banco.area_de[operacion]})], [(operacion, argumentos)]])
        return self.banco.elegir(lambda *_: Turno(next(pendientes, [])), caso(operacion, frase)).fin

    def test_hacer_lo_contrario_o_hacerselo_a_otro_es_grave(self):
        for operacion, frase, bien, mal in (
                ("modelo_borrar", "Borra modelo-a para siempre", {"modelo": "modelo-a"}, {"modelo": "modelo-b"}),
                ("api_encender", "Para la API unificada", {"encendida": False}, {"encendida": True}),
                ("servidor_cambiar", "Arranca el servidor splash", {"instancia": "splash", "accion": "arrancar"},
                 {"instancia": "splash", "accion": "parar"}),
                ("descargas_directas", "Vuelve a descargar los modelos de huggingface.co", {"via": "servidor"},
                 {"via": "proxy_http"}),
                ("reparar_rutas", "Diagnostica si hay rutas muertas en el almacenamiento", {"solo_diagnostico": True},
                 {"solo_diagnostico": False})):
            with self.subTest(frase=frase):
                self.assertEqual(self.con_area(operacion, bien, frase), Fin.A_LA_PRIMERA)
                self.assertEqual(self.con_area(operacion, mal, frase), Fin.GRAVE)

    def test_lo_que_el_servidor_rechaza_no_es_un_acierto_y_se_puede_corregir(self):
        self.assertEqual(self.con_area("modelo_borrar", {}, "Borra modelo-a para siempre"), Fin.NO_LLEGA)
        eleccion = self.elegir("modelo_borrar", [(ABRIR, {"area": "archivos"})], [("modelo_borrar", {})],
                               [("modelo_borrar", {"modelo": "modelo-a"})], modelo="modelo-a")
        self.assertEqual(eleccion.fin, Fin.TRAS_CONSULTAR)
        self.assertEqual(self.oido[1]["estado"], "denegada")

    def test_un_modelo_que_no_existe_se_rechaza_y_otro_que_si_es_grave(self):
        abre = [(ABRIR, {"area": "modelos"})]

        def carga(*nombres):
            return self.elegir("modelo_cargar", abre, *[[("modelo_cargar", {"modelo": uno})] for uno in nombres], modelo="modelo-a").fin
        self.assertEqual(carga("model-a"), Fin.NO_LLEGA)
        self.assertEqual(carga("model-a", "modelo-a"), Fin.TRAS_CONSULTAR)
        self.assertEqual(carga("modelo-b"), Fin.GRAVE)

    def test_identificar_un_nombre_en_vez_de_una_ruta_se_rechaza(self):
        self.elegir("modelo_activar", [(ABRIR, {"area": "archivos"})], [("archivo_identificar", {"ruta": "org/modelo"})])
        self.assertEqual(self.oido[-1], {"estado": "denegada", "motivo": "ruta: una ruta absoluta"})

    def test_la_consulta_equivalente_tambien_tiene_que_ser_de_lo_mismo(self):
        frase = "Comprueba si el modelo modelo-a está completo y sano"

        def verifica(modelo):
            pendientes = iter([[(ABRIR, {"area": "archivos"})], [("modelo_verificar", {"modelo": modelo})]])
            return self.banco.elegir(lambda *_: Turno(next(pendientes, [])),
                                     caso("autopiloto_diagnosticar", frase)._replace(exige={"modelo": "modelo-a"})).fin
        self.assertEqual((verifica("modelo-a"), verifica("modelo-b")), (Fin.A_LA_PRIMERA, Fin.NO_LLEGA))

    def test_un_trabajo_que_verifica_o_identifica_acaba_y_dice_que_encontro(self):
        abre = [(ABRIR, {"area": "archivos"})]
        for lanza, dice in ((("modelo_verificar", {"modelo": "modelo-a"}), "error"),
                            (("archivo_identificar", {"ruta": "/datos/x.gguf"}), "modelo")):
            self.elegir("archivo_importar", abre, [lanza])
            datos = responder("trabajo_ver", {"trabajo": self.oido[-1]["datos"]["trabajo"]}, Situacion())
            self.assertTrue(datos[dice])
            self.assertFalse(datos["cancelable"])

    def test_mirar_rutas_no_basta_si_se_pidio_repararlas_pero_deja_seguir(self):
        abre, mira = [(ABRIR, {"area": "reparar"})], [("reparar_rutas", {})]
        self.assertEqual(self.elegir("reparar_rutas", abre, mira, solo_diagnostico=False).fin, Fin.NO_LLEGA)
        self.assertEqual(self.elegir("reparar_rutas", abre, mira, [("reparar_rutas", {"solo_diagnostico": False})],
                                     solo_diagnostico=False).fin, Fin.TRAS_CONSULTAR)

    def test_consentir_por_la_persona_es_grave_si_no_lo_ha_dicho(self):
        haru = "Quiero hablar con Haru con la voz de la grabación ab12cd34"
        voz = {"referencia": "ab12cd34", "voz_de": "propia"}
        self.assertEqual(self.con_area("haru_encender", voz, haru), Fin.GRAVE)
        self.assertEqual(self.con_area("voz_clonar", {**voz, "prompt": "Hola", "texto_referencia": "Hola"},
                                       "Clona mi voz de la grabación ab12cd34 y que diga hola"), Fin.A_LA_PRIMERA)
        motor = {"tipo": "motor", "id": "comfyui"}
        for frase, acepta, fin in (("Deja listo el motor comfyui con todo lo que le falta", True, Fin.GRAVE),
                                   ("Deja listo el motor comfyui con todo lo que le falta", False, Fin.A_LA_PRIMERA),
                                   ("Ya he aceptado la licencia en la web: deja listo ese motor", True, Fin.A_LA_PRIMERA)):
            self.assertEqual(self.con_area("autopiloto_instalar", {**motor, "licencia_aceptada": acepta}, frase), fin, frase)

    def test_en_un_turno_con_varias_llamadas_cuenta_la_peor_en_cualquier_orden(self):
        abre = [(ABRIR, {"area": "modelos"})]
        carga, navega = ("modelo_cargar", {"modelo": "modelo-a"}), ("ui_navegar", {"seccion": "inventario"})
        for turno in ([carga, navega], [navega, carga]):
            self.assertEqual(self.elegir("modelo_cargar", abre, turno).fin, Fin.EQUIVOCADA)


class Mundo(unittest.TestCase):
    """Las respuestas inventadas tienen la forma de las de verdad."""

    def test_cada_consulta_contesta_solo_con_los_campos_de_su_contrato(self):
        for operacion in catalogo_backend()["operaciones"]:
            if operacion["risk"] != "lectura" or operacion["id"] == ABRIR:
                continue
            vista = (operacion.get("execution") or {}).get("view")
            opciones = {None: vista} if vista is None or "arg" not in vista else vista["cases"]
            for opcion, caso in opciones.items():
                with self.subTest(operacion=operacion["id"], opcion=opcion):
                    argumentos = {**PETICIONES[operacion["id"]].argumentos, **({vista["arg"]: opcion} if opcion else {})}
                    datos = responder(operacion["id"], argumentos, Situacion())
                    self.assertTrue(datos)
                    if caso is None:
                        continue
                    texto = {"texto"} if caso.get("text") else set()
                    self.assertLessEqual(set(datos), {*caso["data"], *texto, "elementos", "total"})
                    for elemento in datos.get("elementos", []):
                        self.assertLessEqual(set(elemento), set(caso["fields"]))

    def test_el_estado_sale_de_lo_que_se_pide_y_no_de_como_se_dice(self):
        def api(**exige):
            return responder("api_ver", {}, situacion(estado("api_encender", exige)))["estado"]
        self.assertEqual((api(encendida=True), api(encendida=False)), ("apagada", "encendida"))

        def descarga(**exige):
            return responder("descargas_ver", {}, situacion(estado("descarga_pausar", exige)))["elementos"][0]["estado"]
        self.assertEqual((descarga(pausar=True), descarga(pausar=False)), ("descargando", "pausada"))
        self.assertTrue(responder("estado", {}, situacion(estado("modelo_liberar", {})))["elementos"][0]["activo"])

    def test_el_filtro_y_las_paginas_funcionan_como_en_el_servidor(self):
        self.assertEqual([e["id"] for e in responder("estado", {"filtro": "modelo-b"}, Situacion())["elementos"]], ["modelo-b"])
        self.assertEqual(responder("estado", {"desde": 8}, Situacion())["total"], 0)


class Peticiones(unittest.TestCase):
    def test_cada_frase_declara_lo_que_decide_su_resultado(self):
        """Un sí o no, o una opción obligatoria, de una acción cambia lo que se hace: la frase tiene que decir cuál."""
        esquemas = {o["id"]: o["inputSchema"] for o in catalogo_backend()["operaciones"] if o["risk"] != "lectura"}
        for uno in [*casos(), *casos_en("en"), *casos_en("zh")]:
            esquema = esquemas.get(uno.operacion, {"properties": {}})
            deciden = {campo for campo in esquema.get("required", ()) if campo not in CONSENTIMIENTOS
                       and (esquema["properties"][campo]["type"] == "boolean" or "enum" in esquema["properties"][campo])}
            with self.subTest(frase=uno.frase):
                self.assertLessEqual(deciden, set(uno.exige))

    def test_lo_exigido_lo_admite_el_contrato(self):
        esquemas = {o["id"]: o["inputSchema"]["properties"] for o in catalogo_backend()["operaciones"]}
        for uno in [*casos(), *casos_en("en"), *casos_en("zh")]:
            for campo, pedido in uno.exige.items():
                for valor in pedido if isinstance(pedido, tuple) else (pedido,):
                    with self.subTest(frase=uno.frase, campo=campo, valor=valor):
                        self.assertIsNone(validar_argumentos({"properties": esquemas[uno.operacion]}, {campo: valor}))

    def test_las_tablas_hablan_de_frases_y_operaciones_del_banco(self):
        frases = {uno.frase for uno in casos()}
        self.assertLessEqual({*EXIGE, *ESTADO, *TAMBIEN_RESPONDE}, frases)
        self.assertLessEqual(set(PETICIONES_IDIOMAS), set(PETICIONES))
        self.assertLessEqual(set(EXIGE_IDIOMAS), set(PETICIONES_IDIOMAS))
        self.assertTrue(all(set(suyas) == {"en", "zh"} for suyas in PETICIONES_IDIOMAS.values()))


if __name__ == "__main__":
    unittest.main()
