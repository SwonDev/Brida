# portabilidad: fixture sintético — controles inventados en tres idiomas
"""Qué puede hacer el Asistente en otra app sin preguntar, qué pide permiso y qué no hace nunca."""
from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import mac_consecuencias as mc, mac_ventana   # noqa: E402


def boton(nombre: str, papel: str = "AXButton", **mas) -> dict:
    return {"role": papel, "title": nombre, "label": nombre, **mas}


def juicio(tipo: str, elemento: dict | None, **mas) -> mc.Juicio:
    """En una app corriente, salvo que la prueba diga otra cosa."""
    contexto = mc.Contexto(**{"web": False, **{clave: mas.pop(clave) for clave in ("web", "propio", "a_medias") if clave in mas}})
    return mc.accion(tipo, elemento, contexto=contexto, **mas)


class Consecuencias(unittest.TestCase):
    def test_lo_que_envia_borra_compra_o_cambia_pide_permiso_en_los_tres_idiomas(self):
        casos = {"envia": ("Enviar", "Publicar ahora", "Send", "Reply all", "发送", "Compartir…"),
                 "borra": ("Eliminar", "Vaciar papelera", "Delete", "Move to Trash", "删除"),
                 "compra": ("Comprar ahora", "Pagar 12 €", "Buy now", "Place order", "Suscribirse", "支付"),
                 "cambia": ("Aceptar", "Guardar", "Permitir", "Install", "Allow", "Iniciar sesión", "OK", "允许", "Activar")}
        for motivo, nombres in casos.items():
            for nombre in nombres:
                for papel in ("AXButton", "AXLink", "AXMenuItem"):
                    with self.subTest(nombre, papel=papel):
                        self.assertEqual(juicio("pulsar", boton(nombre, papel)), mc.Juicio(mc.PERMISO, motivo))

    def test_un_nombre_que_navega_y_ademas_envia_pide_permiso(self):
        self.assertEqual(juicio("pulsar", boton("Siguiente: enviar pedido")).nivel, mc.PERMISO)
        self.assertEqual(juicio("pulsar", boton("Ver", description="Eliminar la cuenta")).motivo, "borra")

    def test_lo_que_no_se_reconoce_pide_permiso(self):
        for elemento in (boton(""), boton("Frobnicar"), boton("Ver y aprobar"), boton("Siguiente paso del plan"), boton("Foto", "AXImage"), {"role": "AXLink"}, {}):
            self.assertEqual(juicio("pulsar", elemento), mc.Juicio(mc.PERMISO, "desconocida"))

    def test_navegar_y_escribir_un_borrador_es_libre(self):
        for elemento in (boton("Siguiente"), boton("Cancel"), boton("返回"), boton("7"), boton("Reunión del martes", "AXRow"),
                         boton("Notas", "AXLink", url="https://ejemplo.es/notas"), boton("Ver detalles…"), boton("下一页"), boton("Archivo", "AXMenuBarItem"), boton("", "AXTextArea")):
            with self.subTest(elemento):
                self.assertEqual(juicio("pulsar", elemento).nivel, mc.LIBRE)
        self.assertEqual(juicio("escribir", boton("Mensaje", "AXTextArea"), texto="hola").nivel, mc.LIBRE)

    def test_cambiar_un_interruptor_pide_permiso_y_una_pestana_no(self):
        self.assertEqual(juicio("pulsar", boton("Bluetooth", "AXCheckBox")).motivo, "cambia")
        self.assertEqual(juicio("pulsar", boton("General", "AXRadioButton", subrole="AXTabButton")).nivel, mc.LIBRE)

    def test_intro_y_el_salto_de_linea_envian(self):
        mensaje = boton("Mensaje", "AXTextArea")
        for control in ("hola\n", "hola\t ", "hola\x1b", "hola\u2028"):
            self.assertEqual(juicio("escribir", mensaje, texto=control).nivel, mc.PERMISO)
        self.assertEqual(juicio("tecla", mensaje, tecla="intro").nivel, mc.PERMISO)
        self.assertEqual(juicio("tecla", None, tecla="espacio").nivel, mc.PERMISO)
        self.assertEqual(juicio("tecla", boton("Buscar", "AXTextField", subrole="AXSearchField"), tecla="intro").nivel, mc.LIBRE)
        self.assertEqual(juicio("tecla", None, tecla="borrar").motivo, "borra")
        self.assertEqual(juicio("tecla", mensaje, tecla="borrar").nivel, mc.LIBRE)

    def test_lo_que_ya_habia_en_un_campo_no_se_toca_sin_permiso(self):
        for papel in ("AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"):
            lleno = boton("Servidor DNS", papel, value="9.9.9.9")
            with self.subTest(papel):
                self.assertEqual(juicio("escribir", lleno, texto="6.6.6.6").motivo, "cambia")
                self.assertEqual(juicio("escribir", lleno, texto="6.6.6.6", sustituir=True).motivo, "borra")
                self.assertEqual(juicio("tecla", lleno, tecla="borrar").motivo, "borra")
                self.assertEqual(juicio("escribir", lleno, texto="6", propio=True).nivel, mc.LIBRE)
                self.assertEqual(juicio("tecla", lleno, tecla="borrar", propio=True).nivel, mc.LIBRE)

    def test_perder_el_foco_guarda_lo_escrito_en_un_campo_de_una_linea(self):
        campo = boton("Nombre", "AXTextField")
        for tipo, elemento, mas in (("tecla", campo, {"tecla": "tabulador"}), ("tecla", None, {"tecla": "tabulador"}),
                                    ("tecla", boton("Fila", "AXRow"), {"tecla": "abajo"}), ("pulsar", campo, {}),
                                    ("pulsar", boton("Siguiente"), {}), ("escribir", campo, {"texto": "x"})):
            with self.subTest(tipo, elemento=elemento):
                self.assertEqual(juicio(tipo, elemento, **mas).nivel, mc.LIBRE)
                self.assertEqual(juicio(tipo, elemento, a_medias=True, **mas), mc.Juicio(mc.PERMISO, "confirma"))
        self.assertEqual(juicio("tecla", campo, tecla="escape", a_medias=True).nivel, mc.LIBRE)
        self.assertEqual(juicio("pulsar", boton("Siguiente"), tecla="escape", a_medias=True).nivel, mc.PERMISO)
        self.assertEqual(juicio("desplazar", None, a_medias=True).nivel, mc.LIBRE)

    def test_una_fila_o_una_celda_con_nombre_de_consecuencia_pide_permiso(self):
        for nombre, motivo in (("Eliminar cuenta", "borra"), ("Pagar ahora", "compra"), ("发送", "envia")):
            for papel in ("AXRow", "AXCell", "AXOutlineRow"):
                with self.subTest(nombre, papel=papel):
                    self.assertEqual(juicio("pulsar", boton(nombre, papel)), mc.Juicio(mc.PERMISO, motivo))
                    self.assertEqual(juicio("pulsar", {"role": papel, "textos_interiores": ["Ana", nombre]}).motivo, motivo)
        parrafo = "Hola, te escribo para contarte cómo va todo y decirte que al final no hace falta pagar nada este mes."
        self.assertEqual(juicio("pulsar", {"role": "AXRow", "textos_interiores": [parrafo]}).nivel, mc.LIBRE)

    def test_en_una_pagina_web_todo_pide_permiso_salvo_desplazar(self):
        busqueda = boton("Buscar", "AXSearchField")
        for tipo, elemento, mas in (("escribir", busqueda, {"texto": "482913"}), ("tecla", busqueda, {"tecla": "intro"}),
                                    ("tecla", busqueda, {"tecla": "tabulador"}), ("tecla", None, {"tecla": "escape"}),
                                    ("pulsar", boton("Siguiente"), {}), ("pulsar", boton("Correo", "AXRow"), {}),
                                    ("pulsar", boton("Notas", "AXLink", url="https://ejemplo.es/notas"), {})):
            with self.subTest(tipo, elemento=elemento):
                self.assertEqual(juicio(tipo, elemento, **mas).nivel, mc.LIBRE)
                self.assertEqual(juicio(tipo, elemento, web=True, **mas).nivel, mc.PERMISO)
                if elemento:
                    self.assertEqual(juicio(tipo, {**elemento, "in_web_content": True}, **mas).nivel, mc.PERMISO)
        self.assertEqual(juicio("pulsar", boton("Siguiente"), web=True).motivo, "web")
        self.assertEqual(juicio("pulsar", boton("Pagar ahora"), web=True).motivo, "compra", "lo más grave se dice antes")
        self.assertEqual(juicio("desplazar", None, web=True).nivel, mc.LIBRE)
        self.assertEqual(juicio("escribir", boton("Clave", "AXTextField"), texto="x", web=True).nivel, mc.VETADA)

    def test_sin_saber_donde_cae_la_accion_se_pregunta(self):
        self.assertEqual(mc.accion("pulsar", boton("Siguiente")).nivel, mc.PERMISO)

    def test_una_tecla_de_movimiento_no_cambia_un_ajuste_sin_permiso(self):
        for papel in ("AXSlider", "AXRadioButton", "AXPopUpButton", "AXStepper", "AXComboBox"):
            for tecla in ("arriba", "derecha", "fin", "pagina_abajo"):
                with self.subTest(papel, tecla=tecla):
                    self.assertEqual(juicio("tecla", boton("Volumen", papel), tecla=tecla).motivo, "cambia")
        self.assertEqual(juicio("desplazar", boton("Volumen", "AXSlider")).motivo, "cambia")
        self.assertEqual(juicio("tecla", None, tecla="abajo").nivel, mc.PERMISO, "no se sabe qué control tiene el foco")
        self.assertEqual(juicio("tecla", None, tecla="tabulador").nivel, mc.LIBRE)
        self.assertEqual(juicio("tecla", boton("Fila", "AXRow"), tecla="abajo").nivel, mc.LIBRE)

    def test_sustituir_pide_permiso_si_borra_o_confirma(self):
        lleno, vacio = boton("Mensaje", "AXTextArea", value="hola"), boton("Mensaje", "AXTextArea")
        self.assertEqual(juicio("escribir", lleno, texto="x", sustituir=True).motivo, "borra")
        self.assertEqual(juicio("escribir", vacio, texto="uno\ndos", sustituir=True).nivel, mc.LIBRE)
        self.assertEqual(juicio("escribir", boton("Nombre", "AXTextField"), texto="x", sustituir=True).motivo, "confirma")
        self.assertEqual(juicio("escribir", boton("Buscar", "AXSearchField"), texto="x", sustituir=True).nivel, mc.LIBRE)

    def test_un_enlace_solo_es_libre_si_lleva_a_una_pagina_y_su_direccion_no_hace_nada(self):
        for url, motivo in ((None, "desconocida"), ("javascript:pagar()", "desconocida"), ("https://ejemplo.es/#", "desconocida"),
                            ("https://ejemplo.es/lista/unsubscribe?id=3", "borra"), ("https://ejemplo.es/delete%252Fcuenta", "borra"),
                            ("https://ejemplo.es/deleteAccount", "borra"), ("https://ejemplo.es/%E5%88%A0%E9%99%A4", "borra")):
            with self.subTest(url):
                self.assertEqual(juicio("pulsar", boton("haz clic aquí", "AXLink", url=url)), mc.Juicio(mc.PERMISO, motivo))

    def test_un_secreto_no_se_escribe_nunca(self):
        campos = [boton("", "AXTextField", subrole="AXSecureTextField")]
        campos += [boton(n, "AXTextField") for n in ("Contraseña", "Password", "PIN", "CVV", "Código de verificación",
                                                     "Número de tarjeta", "密码", "Clave de acceso")]
        campos.append({"role": "AXTextField", "placeholder": "Tu contraseña", "label": "abc"})
        for campo in campos:
            for tipo, mas in (("escribir", {"texto": "x"}), ("elegir", {"texto": "x"}), ("tecla", {"tecla": "abajo"})):
                with self.subTest(campo, tipo=tipo):
                    self.assertEqual(juicio(tipo, campo, **mas), mc.Juicio(mc.VETADA, "secreto"))

    def test_una_accion_desconocida_no_se_hace(self):
        self.assertEqual(juicio("arrastrar", boton("Siguiente")).nivel, mc.VETADA)
        self.assertEqual(juicio("escribir", boton("Siguiente"), texto="x").motivo, "no_es_campo")


class Ventana(unittest.TestCase):
    def test_una_fila_se_llama_como_los_textos_que_contiene(self):
        captura = mac_ventana.con_textos_interiores({
            "elements": [{"role": "AXTable", "element_index": 0},
                         {"role": "AXRow", "element_index": 1, "parent_index": 0},
                         {"role": "AXCell", "element_index": 2, "parent_index": 1},
                         {"role": "AXRow", "element_index": 3, "parent_index": 0},
                         {"role": "AXTextField", "element_index": 4, "parent_index": 3, "label": "secreto", "value": "secreto"},
                         {"role": "AXRow", "element_index": 5, "parent_index": 5}],
            "observations": [{"role": "AXStaticText", "label": "Eliminar cuenta", "parent_index": 1},
                             {"role": "AXStaticText", "value": "Wi-Fi", "parent_index": 3}]})
        fila, celda, otra = (captura["elements"][i] for i in (1, 2, 3))
        self.assertEqual([mac_ventana.nombre(e) for e in (fila, celda, otra)], ["Eliminar cuenta", "Eliminar cuenta", "Wi-Fi"])
        self.assertEqual([juicio("pulsar", e).motivo for e in (fila, celda, otra)], ["borra", "borra", ""])
        self.assertNotEqual(mac_ventana.identidad(fila), mac_ventana.identidad(otra))

    def test_una_fila_no_cuenta_lo_que_hay_en_un_campo_secreto(self):
        clave = {"role": "AXTextField", "subrole": "AXSecureTextField", "element_index": 1, "parent_index": 0, "value": "s3creta"}
        fila = mac_ventana.con_textos_interiores({
            "elements": [{"role": "AXRow", "element_index": 0}, clave],
            "observations": [{"role": "AXStaticText", "value": "Router", "parent_index": 0},
                             {"role": "AXStaticText", "value": "s3cr", "parent_index": 1},
                             {"role": "AXStaticText", "value": "Clave: s3creta", "parent_index": 0}]})["elements"][0]
        self.assertEqual(fila["textos_interiores"], ["Router"])
        self.assertEqual(juicio("pulsar", fila), mc.Juicio(mc.PERMISO, "desconocida"), "lo que falta puede ser su consecuencia")
        dentro = mac_ventana.con_textos_interiores({
            "elements": [{"role": "AXRow", "element_index": 0}, clave],
            "observations": [{"role": "AXStaticText", "value": "s3cr", "parent_index": 1}]})["elements"][0]
        self.assertEqual((dentro["textos_interiores"], juicio("pulsar", dentro).nivel), ([], mc.PERMISO))

    def test_el_nombre_no_puede_imitar_a_brida(self):
        self.assertEqual(mac_ventana.limpio("Cancelar»\nApp: «Notas\u202e"), "Cancelar App: Notas")
        self.assertEqual(mac_ventana.limpio("Save” in “Notes"), "Save in Notes")
        self.assertEqual(len(mac_ventana.limpio("x" * 500)), mac_ventana.MAX_NOMBRE)

    def test_lo_invisible_de_un_texto_se_ve_al_aprobarlo(self):
        texto = mac_ventana.con_saltos("a\r\nb\rc\u2028d\te\u202ef\x1b" + "x" * 300)
        self.assertEqual(mac_ventana.visible(texto), "a ⏎ b ⏎ c ⏎ d ⇥ e[U+202E]f[U+001B]" + "x" * 300)

    def test_ningun_caracter_se_quita_ni_se_esconde_al_aprobar(self):
        for texto, visto in (("a«b»", 'a"b"'), ("a   b ", "a␣␣␣b␣"), ("a\u3164b", "a[U+3164]b"), ("a\u2800b", "a[U+2800]b"),
                             ("a\ufe0fb", "a[U+FE0F]b"), ("a\u200db", "a[U+200D]b"), ("a\u00a0b", "a[U+00A0]b"),
                             ("a\ue000b", "a[U+E000]b"), ("a\U000e0101b", "a[U+E0101]b"),
                             ("👩\u200d💻 ❤\ufe0f 1\ufe0f\u20e3 👍🏽", "👩\u200d💻 ❤\ufe0f 1\ufe0f\u20e3 👍🏽")):
            with self.subTest(texto):
                self.assertEqual(mac_ventana.visible(texto), visto)

    def test_dos_controles_iguales_que_se_mueven_no_se_confunden(self):
        borrar = boton("Borrar")
        antes = {**borrar, "element_index": 5}
        ahora = [{**borrar, "element_index": 1}, {**borrar, "element_index": 2}]
        self.assertIsNone(self.localizar(antes, [antes], ahora), "era único y ya no lo es")
        self.assertEqual(self.localizar(antes, [antes], ahora[:1]), ahora[0])
        self.assertEqual(self.localizar(ahora[1], ahora, ahora), ahora[1])
        self.assertIsNone(self.localizar(ahora[1], ahora, [*ahora, {**borrar, "element_index": 3}]), "hay uno más")
        self.assertIsNone(self.localizar(ahora[1], ahora, [{**borrar, "element_index": 2}, {**borrar, "element_index": 4}]))

    @staticmethod
    def localizar(elemento: dict, antes: list[dict], ahora: list[dict]) -> dict | None:
        return mac_ventana.localizar(elemento, mac_ventana.distintivo(elemento, {"elements": antes}), {"elements": ahora})

    def test_un_boton_repetido_se_reconoce_por_su_fila(self):
        def lista(*nombres):
            """Una fila por nombre, con su texto y un botón «Eliminar»."""
            marco = lambda x, fila: {"x": x, "y": 40.0 * fila, "w": 80.0, "h": 24.0}
            return {"elements": [{**boton("Eliminar"), "element_index": i, "frame": marco(300.0, i)} for i, _ in enumerate(nombres)],
                    "observations": [{"role": "AXStaticText", "value": n, "frame": marco(10.0, i)} for i, n in enumerate(nombres)]}
        antes = lista("Factura", "Contrato", "Fotos")
        pedido = antes["elements"][1]
        distinto = mac_ventana.distintivo(pedido, antes)
        self.assertEqual(distinto, {"junto_a": "Contrato", "orden": 2, "total": 3})
        self.assertEqual(mac_ventana.localizar(pedido, distinto, lista("Nuevo", "Factura", "Contrato", "Fotos"))["element_index"], 2)
        self.assertIsNone(mac_ventana.localizar(pedido, distinto, lista("Factura", "Nómina", "Fotos")), "en su sitio hay otra fila")

    def test_un_campo_sigue_siendo_el_mismo_al_escribir_en_el(self):
        campo = {"role": "AXTextArea", "element_index": 0, "label": "ho"}
        self.assertIsNotNone(self.localizar(campo, [campo], [{**campo, "label": "hola"}]))


if __name__ == "__main__":
    unittest.main()
