"""Lo que se cancela, se apaga o se borra: el Asistente ve de qué se trata, y la persona decide cuando otro pierde algo."""

import unittest
from pathlib import Path
from unittest import mock

from brida_mcp.auditoria import Auditoria
from brida_mcp.confirmaciones import Confirmaciones
from brida_mcp.herramientas import construir_catalogo
from brida_mcp.modelos_control import ModelosControl
from brida_mcp.nucleo import Invocador

from .ayudas import catalogo_backend, directorio_temporal

CATALOGO = catalogo_backend()
COLA = [{"id": "d1", "nombre": "org/bajando", "estado": "descargando", "bytes_hechos": 4_000_000_000, "bytes_total": 9_000_000_000,
         "resumen": {"que": "org/bajando · GGUF"}, "mensaje": "x"},
        {"id": "a1", "nombre": "org/cortado", "estado": "a medias", "bytes_hechos": 6_000_000_000, "mensaje": "Se borra con limpieza_hacer"}]


def _carga(**mas) -> dict:
    return {"diagnostico": {"nombre": "Qwen4 35B-A3B Q4", "cabe_ahora": True}, "contexto": 8192, "apagar": [],
            "confirmacion": {"huella": "h" * 64}, **mas}


class LoQuePierdeAlguien(unittest.TestCase):
    def setUp(self):
        temporal = directorio_temporal()
        self.addCleanup(temporal.cleanup)
        self.lanzadas: list[list[str]] = []
        self.responde: dict[str, object] = {}
        control = ModelosControl("modelos-control")

        def lanzar(_self, argumentos, **_opciones):
            self.lanzadas.append(list(argumentos))
            crudo = next(crudo for orden, crudo in self.responde.items() if " ".join(argumentos).startswith(orden))
            return {"lista": crudo} if isinstance(crudo, list) else crudo

        for nombre, hace in (("_json", lanzar), ("_texto", lambda _s, a, **_o: self.lanzadas.append(list(a)) or "Cancelada")):
            parche = mock.patch.object(ModelosControl, nombre, hace)
            parche.start()
            self.addCleanup(parche.stop)
        raiz = Path(temporal.name)
        self.invocador = Invocador(construir_catalogo(control, lambda _url: None, catalogo=CATALOGO, idioma="es"),
                                   Confirmaciones(raiz / "confirmaciones", None), Auditoria(raiz / "auditoria.jsonl"),
                                   espera_automatica_s=0)

    def test_la_lista_dice_que_modelo_baja_y_cual_se_quedo_a_medias(self):
        self.responde = {"descargas --con-restos": COLA}
        filas = self.invocador.invocar("descargas_ver", {}).datos["elementos"]
        self.assertEqual([(f["id"], f["nombre"], f["estado"]) for f in filas],
                         [("d1", "org/bajando", "descargando"), ("a1", "org/cortado", "a medias")])
        self.assertIn("limpieza_hacer", filas[1]["mensaje"])

    def test_cancelar_una_descarga_ensena_cual_es_y_espera_a_la_persona(self):
        self.responde = {"descargas": COLA[:1]}
        pedida = self.invocador.invocar("descarga_cancelar", {"descarga": "d1"})
        self.assertEqual(pedida.estado, "pendiente_confirmacion")
        self.assertIn("org/bajando: lleva 4.0 GB de 9.0 GB", pedida.confirmacion["impacto"])
        self.assertEqual(self.lanzadas, [["descargas"]], "aún no se ha cancelado nada")

    def test_lo_que_se_quedo_a_medias_no_se_cancela(self):
        self.responde = {"descargas": COLA[:1]}
        fallo = self.invocador.invocar("descarga_cancelar", {"descarga": "a1"})
        self.assertEqual(fallo.estado, "error")
        self.assertIn("no está en la lista", fallo.motivo)

    def test_cancelar_la_puesta_en_marcha_pregunta_porque_borra_lo_descargado(self):
        pedida = self.invocador.invocar("puesta_en_marcha_parar", {})
        self.assertEqual((pedida.estado, self.lanzadas), ("pendiente_confirmacion", []))
        self.assertIn("se borra lo que llevaba descargado", pedida.confirmacion["impacto"])

    def test_encender_un_modelo_solo_pregunta_si_apaga_otro(self):
        self.responde = {"modelo cargar": _carga()}
        sola = self.invocador.invocar("modelo_cargar", {"modelo": "qwen4"}).confirmacion
        self.assertEqual((sola["impacto"], sola["argumentos"]), ("Cargar un modelo", {"modelo": "qwen4"}), "la app la firma sin preguntar")

    def test_encender_un_modelo_que_apaga_otros_los_nombra_todos(self):
        self.responde = {"modelo cargar": _carga(apagar=[{"id": "g", "nombre": "Glimmer 30B", "gib": 22.1}, {"id": "m", "nombre": "Mistral 5 Nano", "gib": 58}])}
        pedida = self.invocador.invocar("modelo_cargar", {"modelo": "qwen4"}).confirmacion
        self.assertNotIn("argumentos", pedida, "sin ellos la app enseña la tarjeta")
        for nombre in ("Glimmer 30B", "Mistral 5 Nano"):
            self.assertIn(f"• {nombre}", pedida["impacto"])

    def test_parar_un_servidor_solo_pregunta_si_corta_respuestas(self):
        def pide(en_vuelo, **argumentos):
            self.responde = {"servidor-motor preparar": {"preparacion": {"huella": "h", "en_vuelo": en_vuelo}},
                             "servidor-motor confirmar": {"resultado": {"activa": False, "cambio": True}}}
            return self.invocador.invocar("servidor_cambiar", {"instancia": "splash", **argumentos})

        self.assertEqual(pide(0, accion="parar").estado, "ejecutada")
        self.assertEqual(pide(2, accion="arrancar").estado, "ejecutada")
        pedida = pide(2, accion="parar")
        self.assertEqual(pedida.estado, "pendiente_confirmacion")
        self.assertIn("se cortan las respuestas en curso (2)", pedida.confirmacion["impacto"])


if __name__ == "__main__":
    unittest.main()
