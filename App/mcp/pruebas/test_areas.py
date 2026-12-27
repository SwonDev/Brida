"""Las áreas: qué herramientas ve el modelo y cuáles puede usar la persona."""

import json
import unittest

from pathlib import Path

from brida_mcp.areas import ABRIR, LISTAS, MAX_DIRECTAS, NUCLEO, Areas
from brida_mcp.auditoria import Auditoria
from brida_mcp.confirmaciones import Confirmaciones
from brida_mcp.herramientas import construir_catalogo
from brida_mcp.modelos_control import ModelosControl
from brida_mcp.nucleo import ErrorHerramienta, Invocador
from brida_mcp.servidor import _describir

from .ayudas import catalogo_backend, directorio_temporal
from .firma_prueba import firmar_pendiente, nuevo_par

MODELOS = [f"modelo_{i}" for i in range(MAX_DIRECTAS)]
REPARTO = {ABRIR: NUCLEO, "estado": NUCLEO, "salud": "consultas", "consumo": "consultas", **dict.fromkeys(MODELOS, "modelos")}


def vistas(areas: Areas) -> set[str]:
    return {nombre for nombre in REPARTO if areas.visible(nombre)}


class Reparto(unittest.TestCase):
    def test_se_ve_el_nucleo_y_una_sola_area(self):
        areas = Areas(REPARTO)
        self.assertEqual(vistas(areas), {ABRIR, "estado"})
        self.assertEqual(areas.abrir("consultas"), {"area": "consultas", "herramientas": ["salud", "consumo"], "aviso": LISTAS})
        self.assertEqual(vistas(areas), {ABRIR, "estado", "salud", "consumo"})
        areas.abrir("modelos")
        self.assertEqual(vistas(areas), {ABRIR, "estado", *MODELOS})

    def test_solo_avisa_cuando_la_lista_cambia(self):
        areas = Areas(REPARTO)
        self.assertFalse(areas.consumir_cambio())
        areas.abrir("consultas")
        self.assertTrue(areas.consumir_cambio())
        areas.abrir("consultas")
        self.assertFalse(areas.consumir_cambio())

    def test_lo_que_espera_a_la_persona_se_mantiene_al_cambiar_de_area(self):
        areas = Areas(REPARTO)
        areas.retener("salud")
        areas.abrir("modelos")
        self.assertEqual(vistas(areas), {ABRIR, "estado", "salud", *MODELOS}, "solo ella, no su área")
        areas.retener(None)
        self.assertNotIn("salud", vistas(areas))

    def test_una_persona_con_pocas_herramientas_las_ve_todas_y_no_abre_areas(self):
        areas = Areas(REPARTO, {"estado", "salud", "modelo_1"})
        self.assertEqual(vistas(areas), {"estado", "salud", "modelo_1"})

    def test_la_lista_de_la_persona_manda_sobre_el_area(self):
        areas = Areas(REPARTO, set(REPARTO) - {"salud", "consumo"})
        self.assertEqual(vistas(areas), {ABRIR} | {"estado"} if len(MODELOS) > MAX_DIRECTAS else vistas(areas))
        self.assertFalse(areas.permitida("salud"))
        with self.assertRaisesRegex(ErrorHerramienta, "no puede usar"):
            areas.abrir("consultas")
        self.assertNotIn("salud", vistas(areas))


class LoQueSePideConLasMismasPalabras(unittest.TestCase):
    """Está en la misma área: si no, un modelo local abre la que no es y se conforma con lo que ve en ella."""

    JUNTAS = {
        "el disco": ("disco_ver", "modelos_tamano", "limpieza_ver", "espacio_retenido_ver", "mudanza_ensayar"),
        "los servidores, de Brida o de otro programa": (
            "servidores_ver", "servidor_cambiar", "registros_ver", "procesos_sueltos_ver", "proceso_cerrar"),
        "sacar de la memoria uno o todos": ("modelo_liberar", "memoria_vaciar", "imagen_servidor"),
        "lo que está en el Mac y Brida no usa": (
            "archivos_locales_ver", "archivo_importar", "modelos_sincronizar", "modelo_activar"),
        "que otros programas o equipos usen los modelos": (
            "api_encender", "red_local_cambiar", "puertos_cambiar", "modelo_puerto"),
        "lo que Brida propone": ("modelos_recomendados", "modelo_ignorar"),
        "lo que falla": ("salud_ver", "diagnostico_ver", "problema_reparar", "problema_descargar", "modo_seguro_activar"),
        "cómo se generó algo y repetirlo": ("generacion_ver", "generacion_repetir"),
        "un objeto 3D": ("imagenes_para_3d", "objeto3d_crear", "objeto3d_construir", "objeto3d_cambiar", "persona3d_crear"),
        "un trabajo": ("trabajo_ver", "trabajo_cancelar"),
        "la memoria que hará falta": ("memoria_ver", "modelo_prever", "modelo_cabe"),
        "lo de X": ("x_novedades", "x_leer", "x_guardados_ver", "x_marcadores_traer", "x_categoria_guardar", "x_guardado_anotar", "x_descubrir_ver",
                    "internet_buscar", "internet_leer"),
        "lo que sabe de la persona": ("personal_ver", "personal_recordar", "personal_recuerdo"),
        "quitar un motor": ("motor_desinstalar", "motor_retirar", "motor_conservar"),
    }

    def test_cada_grupo_comparte_area(self):
        area_de = {operacion["id"]: operacion["area"] for operacion in catalogo_backend()["operaciones"]}
        for asunto, operaciones in self.JUNTAS.items():
            with self.subTest(asunto=asunto):
                self.assertEqual(len({area_de[id_] for id_ in operaciones}), 1, {id_: area_de[id_] for id_ in operaciones})


class Presupuesto(unittest.TestCase):
    """Lo que ocupan las herramientas en el contexto de un modelo local."""

    MAX_BYTES = 12_500
    MAX_HERRAMIENTAS = 30
    # La que espera a la persona se suma a lo que haya abierto.
    MAX_BYTES_EN_ESPERA = 1_000

    def setUp(self):
        self.catalogo = catalogo_backend()
        self.herramientas = construir_catalogo(ModelosControl("modelos-control"), lambda _url: None,
                                               catalogo=self.catalogo)
        # Lo que un harness pasa al modelo de cada herramienta: su nombre, su descripción y su esquema.
        self.ocupa = {h.nombre: len(json.dumps({campo: _describir(h)[campo] for campo in
                                                ("name", "description", "inputSchema")}, ensure_ascii=False).encode())
                      for h in self.herramientas}

    def test_el_nucleo_con_cualquier_area_cabe_en_el_contexto_de_un_modelo_local(self):
        por_area: dict[str, list[str]] = {}
        for operacion in self.catalogo["operaciones"]:
            por_area.setdefault(operacion["area"], []).append(operacion["id"])
        self.assertEqual(set(por_area), set(self.catalogo["areas"]))
        nucleo = por_area.pop(NUCLEO)
        for area, nombres in por_area.items():
            with self.subTest(area=area):
                juntas = nucleo + nombres
                self.assertLessEqual(len(juntas), self.MAX_HERRAMIENTAS)
                self.assertLessEqual(sum(self.ocupa[nombre] for nombre in juntas), self.MAX_BYTES)

    def test_una_peticion_pendiente_solo_suma_su_herramienta_y_cancelada_no_suma_nada(self):
        espera = "entrenamiento_lora_cancelar"
        self.assertLessEqual(max(self.ocupa[h.nombre] for h in self.herramientas if h.confirmable), self.MAX_BYTES_EN_ESPERA)
        por_herramienta = {operacion["id"]: operacion["area"] for operacion in self.catalogo["operaciones"]}
        secreto, publica = nuevo_par()
        with directorio_temporal() as tmp:
            confirmaciones = Confirmaciones(Path(tmp) / "confirmaciones", publica)
            areas = Areas(por_herramienta)
            invocador = Invocador(self.herramientas, confirmaciones, Auditoria(Path(tmp) / "auditoria.jsonl"), areas)

            def vistas_con(area):
                areas.abrir(area)
                return {h.nombre for h in invocador.catalogo()}

            def esperadas(area):
                return {nombre for nombre, suya in por_herramienta.items() if suya in (NUCLEO, area)}

            cid = invocador.invocar(espera, {"trabajo_id": "job-01"}).confirmacion["id"]
            for area in set(self.catalogo["areas"]) - {NUCLEO}:
                self.assertEqual(vistas_con(area), esperadas(area) | {espera}, area)
            self.assertTrue(confirmaciones.cancelar(cid, firmar_pendiente(secreto, confirmaciones, cid, "cancelada")))
            for area in set(self.catalogo["areas"]) - {NUCLEO}:
                self.assertEqual(vistas_con(area), esperadas(area), area)


if __name__ == "__main__":
    unittest.main()
