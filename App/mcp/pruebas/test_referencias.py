"""Los nombres con los que se habla de un modelo, un motor o un programa llegan a la orden como su identificador."""

import unittest
from pathlib import Path

from brida_mcp.auditoria import Auditoria
from brida_mcp.confirmaciones import Confirmaciones
from brida_mcp.nucleo import ErrorHerramienta, Herramienta, Invocador, Nivel
from brida_mcp.referencias import Referencias, encajar, parecidas

from .ayudas import catalogo_backend, directorio_temporal, leer_registro

FILAS = [
    {"id": "qwen4-35b-a3b", "nombre": "Qwen4 35B-A3B", "recurso": "autor/Qwen4-35B-A3B-GGUF"},
    {"id": "qwen3.5-0.8b", "nombre": "Qwen3.5 0.8B", "recurso": "autor/Qwen3.5-0.8B"},
    {"id": "muse-glimmer-1.5-30b", "nombre": "Explora 2 30B sin censura", "recurso": "autor/Muse-Glimmer-1.5"},
    {"id": "mistral-5-nano-95b", "nombre": "Mistral 5 Nano 95B"}]
CATALOGO = catalogo_backend()
PROPIEDADES = {operacion["id"]: operacion["inputSchema"] for operacion in CATALOGO["operaciones"]}


def referencias(filas=FILAS) -> tuple[Referencias, list[str]]:
    pedidas: list[str] = []

    def leer(id_):
        pedidas.append(id_)
        return filas if id_ == "estado" else [{"id": "mtplx"}, {"id": "omlx"}, {"id": "llamacpp"}]
    return Referencias(CATALOGO["referencias"], leer), pedidas


class ComoSeLlama(unittest.TestCase):
    def test_vale_su_id_su_nombre_o_lo_que_lo_distingue(self):
        for pedido, esperado in {
                "qwen4-35b-a3b": ["qwen4-35b-a3b"], "Qwen4": ["qwen4-35b-a3b"], "qwen 4": ["qwen4-35b-a3b"],
                "Qwen4 35B-A3B": ["qwen4-35b-a3b"], "autor/Qwen4-35B-A3B-GGUF": ["qwen4-35b-a3b"],
                "Glimmer": ["muse-glimmer-1.5-30b"], "Muse Glimmer 1.5": ["muse-glimmer-1.5-30b"], "MISTRAL": ["mistral-5-nano-95b"],
                "Qwen": ["qwen4-35b-a3b", "qwen3.5-0.8b"], "Qwen3": [], "Qwen4 8B": [], "30B": [], "4b": [], "Llama": [], "": []}.items():
            with self.subTest(pedido=pedido):
                self.assertEqual([fila["id"] for fila in encajar(pedido, FILAS, ("id", "nombre", "recurso"))], esperado)

    def test_un_id_exacto_gana_a_otro_que_lo_contiene(self):
        filas = [{"id": "qwen4-35b-a3b"}, {"id": "qwen4-35b-a3b-otro"}]
        self.assertEqual(encajar("qwen4-35b-a3b", filas, ("id",)), filas[:1])
        self.assertEqual(encajar("qwen4", filas, ("id",)), filas)


    def test_otra_cuantizacion_otro_formato_u_otro_autor_no_es_el_instalado(self):
        campos = ("id", "nombre", "recurso")
        for pedido in ("Qwen4 Q8", "qwen4-35b-a3b-mlx", "Qwen4 35B-A3B 8bit", "otro-autor/Qwen4-35B-A3B"):
            with self.subTest(pedido=pedido):
                self.assertEqual(encajar(pedido, FILAS, campos), [])
                self.assertEqual([fila["id"] for fila in parecidas(pedido, FILAS, campos)], ["qwen4-35b-a3b"])
        self.assertEqual(parecidas("Qwen4 sin censura", FILAS, campos), [], "eso sí se dice en su nombre")


class Resolver(unittest.TestCase):
    def test_cada_argumento_recibe_lo_que_espera_su_orden(self):
        for id_, argumentos, esperado in (
                ("modelo_cargar", {"modelo": "Glimmer"}, {"modelo": "muse-glimmer-1.5-30b"}),
                ("personal_favorito", {"accion": "anadir", "modelo": "Qwen4"}, {"accion": "anadir", "modelo": "autor/Qwen4-35B-A3B-GGUF"}),
                ("motor_instalar", {"motor": "oMLX"}, {"motor": "omlx"}), ("motor_instalar", {"motor": "llama.cpp"}, {"motor": "llamacpp"}),
                ("personal_proyecto", {"accion": "editar", "cual": "Glimmer", "modelo": ""}, None)):
            with self.subTest(id_=id_, argumentos=argumentos):
                self.assertEqual(referencias()[0].resolver(PROPIEDADES[id_], argumentos).argumentos, esperado or argumentos)

    def test_un_repositorio_escrito_entero_no_se_cambia_por_uno_instalado_que_se_llama_igual(self):
        suyo, pedidas = referencias()
        for modelo in ("Qwen/Qwen4-35B-A3B", "civitai:1234"):
            self.assertEqual(suyo.resolver(PROPIEDADES["personal_favorito"], {"modelo": modelo}).argumentos, {"modelo": modelo})
        self.assertEqual(pedidas, [])

    def test_un_id_ya_visto_no_vuelve_a_preguntar(self):
        suyo, pedidas = referencias()
        for _ in range(3):
            suyo.resolver(PROPIEDADES["modelo_cargar"], {"modelo": "qwen4-35b-a3b"})
        self.assertEqual(pedidas, ["estado"])

    def test_si_encajan_varios_o_ninguno_dice_cuales_hay_y_no_elige(self):
        for modelo, dice in (("Qwen", "qwen4-35b-a3b, qwen3.5-0.8b"), ("Llama 4", "Los que hay: mistral-5-nano-95b")):
            with self.subTest(modelo=modelo), self.assertRaisesRegex(ErrorHerramienta, dice):
                referencias()[0].resolver(PROPIEDADES["modelo_borrar"], {"modelo": modelo})

    def test_lo_que_solo_se_parece_se_pregunta_aunque_haya_uno(self):
        for id_ in ("modelo_borrar", "modelo_cargar"):
            with self.subTest(id_=id_), self.assertRaisesRegex(ErrorHerramienta, "Lo más parecido: qwen4-35b-a3b") as fallo:
                referencias()[0].resolver(PROPIEDADES[id_], {"modelo": "qwen4-35b-a3b-mlx"})
            self.assertEqual(fallo.exception.varios, ("qwen4-35b-a3b",))

    def test_entre_varios_tambien_se_dice_el_que_no_tiene_repositorio(self):
        filas = [FILAS[0], {"id": "qwen4-8b", "nombre": "Qwen4 8B"}]
        with self.assertRaisesRegex(ErrorHerramienta, "autor/Qwen4-35B-A3B-GGUF, qwen4-8b"):
            referencias(filas)[0].resolver(PROPIEDADES["personal_favorito"], {"accion": "anadir", "modelo": "Qwen4"})

    def test_lo_que_puede_valer_pasa_con_la_lista_por_si_falla(self):
        resueltos = referencias()[0].resolver(PROPIEDADES["modelo_cargar"], {"modelo": "otro-modelo"})
        self.assertEqual(resueltos.argumentos, {"modelo": "otro-modelo"})
        self.assertIn("qwen4-35b-a3b", resueltos.pista)

    def test_sin_repositorio_conocido_dice_que_pedir(self):
        with self.assertRaisesRegex(ErrorHerramienta, "«autor/modelo»"):
            referencias()[0].resolver(PROPIEDADES["personal_favorito"], {"modelo": "Mistral"})

    def test_sin_poder_leer_la_lista_el_valor_llega_tal_cual(self):
        def leer(_id):
            raise ErrorHerramienta("no responde")
        suyo = Referencias(CATALOGO["referencias"], leer)
        self.assertEqual(suyo.resolver(PROPIEDADES["modelo_cargar"], {"modelo": "Qwen4"}).argumentos, {"modelo": "Qwen4"})


class LoQueSeFirma(unittest.TestCase):
    """La persona aprueba, y la auditoría guarda, el identificador que se va a usar; nunca el nombre que escribió el modelo."""

    def setUp(self):
        temporal = directorio_temporal()
        self.addCleanup(temporal.cleanup)
        self.raiz, self.hechas = Path(temporal.name), []

        def ejecutar(argumentos):
            self.hechas.append(argumentos)
            raise ErrorHerramienta("no está en el catálogo.")
        borrar = Herramienta(
            nombre="modelo_borrar", nivel=Nivel.DESTRUCTIVA, descripcion="", esquema=PROPIEDADES["modelo_borrar"], ejecutar=ejecutar,
            impacto=lambda a, _p: f"Borra «{a['modelo']}»", objetivo=lambda a: a["modelo"], exige=lambda _a, _p: True)
        cargar = Herramienta(nombre="modelo_cargar", nivel=Nivel.LECTURA, descripcion="", esquema=PROPIEDADES["modelo_cargar"], ejecutar=ejecutar)
        self.invocador = Invocador([borrar, cargar], Confirmaciones(self.raiz / "confirmaciones", None),
                                   Auditoria(self.raiz / "auditoria.jsonl"), referencias=referencias()[0])

    def test_la_tarjeta_la_huella_y_la_auditoria_llevan_el_id(self):
        pedida = self.invocador.invocar("modelo_borrar", {"modelo": "Glimmer"})
        self.assertEqual(pedida.confirmacion["impacto"], "Borra «muse-glimmer-1.5-30b»")
        self.assertEqual(leer_registro(self.raiz / "auditoria.jsonl")[-1]["argumentos"], {"modelo": "muse-glimmer-1.5-30b"})
        # Repetirla con el id, o con el nombre, es la misma llamada.
        for modelo in ("Glimmer", "muse-glimmer-1.5-30b"):
            repetida = self.invocador.invocar("modelo_borrar", {"modelo": modelo}, pedida.confirmacion["id"])
            self.assertEqual(repetida.estado, "pendiente_confirmacion")

    def test_con_dos_que_encajan_no_se_pide_permiso_para_ninguno(self):
        dudosa = self.invocador.invocar("modelo_borrar", {"modelo": "Qwen"}).a_dict()
        self.assertEqual((dudosa["estado"], dudosa["varios"]), ("denegada", ["qwen4-35b-a3b", "qwen3.5-0.8b"]))
        self.assertFalse(list((self.raiz / "confirmaciones").glob("pendientes/*.json")))

    def test_lo_que_no_se_resuelve_no_deja_en_la_auditoria_lo_que_se_escribio(self):
        for pedido in ("Qwen", "Mi secreto, el de casa"):
            motivo = self.invocador.invocar("modelo_borrar", {"modelo": pedido}).motivo
            self.assertIn(pedido, motivo)
        auditoria = (self.raiz / "auditoria.jsonl").read_text(encoding="utf-8")
        self.assertNotIn("Qwen", auditoria)
        self.assertNotIn("secreto", auditoria)
        self.assertIn("modelo no se pudo resolver", auditoria)

    def test_un_fallo_con_algo_que_no_esta_dice_lo_que_hay(self):
        fallo = self.invocador.invocar("modelo_cargar", {"modelo": "otro-modelo"})
        self.assertEqual(self.hechas, [{"modelo": "otro-modelo"}])
        self.assertRegex(fallo.motivo, r"^no está en el catálogo\. Los que hay: .*qwen4-35b-a3b")


class ElCatalogo(unittest.TestCase):
    def test_lo_que_nombra_un_modelo_un_motor_o_un_programa_admite_su_nombre(self):
        """Una operación nueva con `modelo` tiene que decir a qué lista se refiere, o explicar aquí por qué no."""
        otros = {"imagen_crear", "imagen_editar", "video_crear", "voz_crear", "audio_transcribir", "musica_crear", "galeria_ver",
                 "galeria_buscar", "generacion_componentes", "imagen_servidor", "voz_elegir", "haru_encender", "benchmark_multimedia",
                 "modelo_variantes"}
        sin_lista = {operacion["id"] for operacion in CATALOGO["operaciones"]
                     for nombre, spec in operacion["inputSchema"]["properties"].items()
                     if nombre in ("modelo", "instancia", "harness") and "refiere" not in spec}
        self.assertEqual(sin_lista - otros - {"peticion_abortar"}, set())

    def test_el_modelo_no_lee_a_que_lista_se_refiere_cada_argumento(self):
        from brida_mcp.servidor import _sin_limites
        self.assertNotIn("refiere", _sin_limites(PROPIEDADES["modelo_cargar"])["properties"]["modelo"])


if __name__ == "__main__":
    unittest.main()
