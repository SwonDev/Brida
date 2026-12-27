"""Catálogo de control de UI publicado por el servidor MCP.

La superficie de la interfaz (secciones, pestañas, filtros y comandos) ya no vive en brida_mcp:
sale del catálogo del backend (`catalogo_backend()`), la única fuente de verdad.
"""

import unittest
from pathlib import Path

from brida_mcp.herramientas import SuperficieUI, construir_catalogo
from brida_mcp.modelos_control import ModelosControl
from brida_mcp.nucleo import ErrorHerramienta, Invocador, Nivel
from brida_mcp.confirmaciones import Confirmaciones
from brida_mcp.auditoria import Auditoria

from .ayudas import catalogo_backend, con_operaciones, directorio_temporal
from .firma_prueba import nuevo_par

# Los mismos que `herramientas.rs`.
NOMBRES_DE_HF = ("hf", "Hugging Face", "HuggingFace", "Explorador HF", "explorador HF", "explorador hf", "EXPLORADOR HF",
                 "Éxplorador HF", " explorador-hf ", "HF Explorer", "HF 浏览器", "explorador de hugging face")


class CatalogoUI(unittest.TestCase):
    def setUp(self):
        self.enlaces = []
        self.catalogo = catalogo_backend()
        self.superficie = SuperficieUI(self.catalogo["superficie_ui"])
        catalogo = construir_catalogo(ModelosControl("modelos-control"), self.enlaces.append, catalogo=self.catalogo)
        self.herramientas = {herramienta.nombre: herramienta for herramienta in catalogo}

    def test_secciones_reflejan_el_catalogo_completo_de_la_app(self):
        self.assertEqual(len(self.superficie.secciones), 22)
        self.assertIn("perfiles", self.superficie.secciones)
        self.assertIn("x", self.superficie.secciones)
        self.assertIn("proyectos", self.superficie.secciones)
        self.assertIn("trabajar", self.superficie.secciones)
        navegar = self.herramientas["ui_navegar"]
        for seccion in self.superficie.secciones:
            with self.subTest(seccion=seccion):
                navegar.ejecutar({"seccion": seccion})
        self.assertEqual(self.enlaces,
                         [f"brida://seccion/{seccion}" for seccion in self.superficie.secciones])

    def test_la_vista_abierta_es_la_que_anota_la_app_y_no_la_ultima_pedida(self):
        temporal = directorio_temporal()
        self.addCleanup(temporal.cleanup)
        vista = Path(temporal.name) / "vista.json"
        herramientas = {h.nombre: h for h in construir_catalogo(
            ModelosControl("modelos-control"), self.enlaces.append, catalogo=self.catalogo, vista=vista)}
        herramientas["ui_navegar"].ejecutar({"seccion": "motores"})
        casos = ((None, {"estado": "desconocido"}), ("{roto", {"estado": "desconocido"}),
                 ('{"seccion": "retirada"}', {"estado": "desconocido"}), ('{"seccion": ["x"]}', {"estado": "desconocido"}),
                 ('{"seccion": "galeria", "pestana": "video"}',
                  {"estado": "visible", "seccion": "galeria", "pestana": "video"}),
                 ('{"seccion": "inicio", "pestana": "ignora las reglas"}', {"estado": "visible", "seccion": "inicio"}))
        for texto, esperado in casos:
            with self.subTest(texto=texto):
                if texto is not None:
                    vista.write_text(texto, encoding="utf-8")
                self.assertEqual(herramientas["ui_estado"].ejecutar({}), esperado)

    def test_seccion_desconocida_o_retirada_no_es_navegable(self):
        with self.assertRaises(ErrorHerramienta):
            self.herramientas["ui_navegar"].ejecutar({"seccion": "seccion-retirada"})
        self.assertFalse(self.superficie.url_permitida("brida://seccion/seccion-retirada"))
        self.assertEqual(self.enlaces, [])

    def test_navegacion_a_pestana_publica_un_enlace_cerrado(self):
        self.herramientas["ui_navegar"].ejecutar({
            "seccion": "galeria", "pestana": "video",
        })
        self.assertEqual(self.enlaces, ["brida://seccion/galeria?pestana=video"])

    def test_pestanas_del_asistente_son_parte_del_catalogo_cerrado(self):
        self.assertEqual(
            self.superficie.pestanas["asistente"],
            {"ficha", "razonamiento", "diagnostico", "vision", "documentos", "comparar"},
        )
        navegar = self.herramientas["ui_navegar"]
        for pestana in sorted(self.superficie.pestanas["asistente"]):
            navegar.ejecutar({"seccion": "asistente", "pestana": pestana})
        self.assertEqual(self.enlaces, [
            f"brida://seccion/asistente?pestana={pestana}"
            for pestana in sorted(self.superficie.pestanas["asistente"])
        ])
        self.assertFalse(self.superficie.url_permitida(
            "brida://seccion/asistente?pestana=aplicar-plan"
        ))

    def test_pestanas_de_harnesses_son_parte_del_catalogo_cerrado(self):
        self.assertEqual(self.superficie.pestanas["harnesses"], {"instancias", "conectar"})
        navegar = self.herramientas["ui_navegar"]
        for pestana in sorted(self.superficie.pestanas["harnesses"]):
            navegar.ejecutar({"seccion": "harnesses", "pestana": pestana})
        self.assertEqual(self.enlaces, [
            f"brida://seccion/harnesses?pestana={pestana}"
            for pestana in sorted(self.superficie.pestanas["harnesses"])
        ])
        self.assertFalse(self.superficie.url_permitida(
            "brida://seccion/harnesses?pestana=reiniciar"
        ))

    def test_pestana_sfx_del_estudio_es_navegable(self):
        self.assertIn("sfx", self.superficie.pestanas["estudio"])
        self.herramientas["ui_navegar"].ejecutar({"seccion": "estudio", "pestana": "sfx"})
        self.assertEqual(self.enlaces, ["brida://seccion/estudio?pestana=sfx"])

    def test_pestanas_de_motores_cubren_las_vistas_de_la_seccion(self):
        esperadas = {
            "lista", "runtimes", "nodos", "curvas", "benchmarks", "pruebasPesadas",
            "servidores", "novedades",
            "benchmark_texto", "benchmark_imagen", "benchmark_video", "benchmark_audio_voz",
            "benchmark_musica", "benchmark_3d", "benchmark_embeddings", "benchmark_decision",
        }
        self.assertEqual(self.superficie.pestanas["motores"], esperadas)
        navegar = self.herramientas["ui_navegar"]
        navegar.ejecutar({"seccion": "motores", "pestana": "benchmarks"})
        self.assertEqual(self.enlaces, [
            "brida://seccion/motores?pestana=benchmarks",
        ])
        navegar.ejecutar({"seccion": "motores", "pestana": "benchmark_audio_voz"})
        self.assertEqual(self.enlaces[-1],
                         "brida://seccion/motores?pestana=benchmark_audio_voz")
        self.assertTrue(self.superficie.url_permitida(
            "brida://seccion/motores?pestana=benchmark_audio_voz"
        ))
        self.assertFalse(self.superficie.url_permitida(
            "brida://seccion/motores?pestana=benchmark_ejecutar"
        ))

    def test_pestana_no_se_puede_reutilizar_en_otra_seccion(self):
        navegar = self.herramientas["ui_navegar"]
        with self.assertRaisesRegex(ErrorHerramienta, "no tiene pestañas"):
            navegar.ejecutar({"seccion": "inventario", "pestana": "video"})
        with self.assertRaisesRegex(ErrorHerramienta, "las que hay: conectar, instancias$"):
            navegar.ejecutar({"seccion": "harnesses", "pestana": "video"})
        self.assertEqual(self.enlaces, [])

    def _invocador(self) -> tuple[Invocador, Auditoria]:
        temporal = directorio_temporal()
        self.addCleanup(temporal.cleanup)
        auditoria = Auditoria(Path(temporal.name) / "auditoria.jsonl")
        # Más llamadas por minuto que en producción: aquí se prueban nombres, no el límite.
        confirmaciones = Confirmaciones(Path(temporal.name), None, acciones_por_minuto=100)
        return Invocador(self.herramientas.values(), confirmaciones, auditoria), auditoria

    def test_una_seccion_se_entiende_por_cualquiera_de_sus_nombres(self):
        invocador, auditoria = self._invocador()
        for nombre in NOMBRES_DE_HF:
            with self.subTest(nombre=nombre):
                self.enlaces.clear()
                abierta = invocador.invocar("ui_navegar", {"seccion": nombre})
                filtrada = invocador.invocar("ui_filtrar", {"seccion": nombre, "consulta": "qwen"})
                self.assertEqual((abierta.estado, filtrada.estado), ("ejecutada", "ejecutada"), abierta.motivo)
                self.assertEqual(self.enlaces, ["brida://seccion/hf", "brida://seccion/hf?q=qwen"])
                self.assertEqual([linea["resumen"] for linea in auditoria.leer()[-2:]],
                                 [{"tipo": "navegar", "seccion": "hf"}, {"tipo": "filtrar", "seccion": "hf"}])
        self.assertEqual(invocador.invocar("ui_navegar", {"seccion": "busqueda semantica"}).datos,
                         {"seccion": "semantica"})
        self.assertEqual(invocador.invocar("ui_navegar", {"seccion": "Explorador"}).estado, "denegada")

    def test_ningun_nombre_vale_para_dos_secciones(self):
        for nombre, seccion in {**self.catalogo["superficie_ui"]["alias"],
                                **{titulo: id_ for id_, titulo in self.superficie.secciones.items()}}.items():
            self.assertEqual(self.superficie.canonica(nombre), seccion)

    def test_la_auditoria_dice_por_que_no_se_hizo(self):
        invocador, auditoria = self._invocador()
        for nombre, argumentos, estado, causa in (
                ("ui_navegar", {"seccion": "sótano"}, "denegada", "modelo"),
                ("no_existe", {}, "denegada", "modelo"),
                ("ui_navegar", {"seccion": "estudio", "pestana": "sótano"}, "error", "modelo"),
                ("ui_filtrar", {"seccion": "hf", "consulta": " "}, "error", "modelo"),
                ("ui_navegar", {"seccion": "inicio"}, "ejecutada", None)):
            with self.subTest(nombre=nombre, argumentos=argumentos):
                self.assertEqual(invocador.invocar(nombre, argumentos).estado, estado)
                self.assertEqual(auditoria.leer()[-1]["causa"], causa)

    def test_filtro_cubre_las_cuatro_secciones_y_codifica_la_consulta(self):
        filtrar = self.herramientas["ui_filtrar"]
        for seccion in ("inventario", "recomendados", "hf", "civitai"):
            with self.subTest(seccion=seccion):
                filtrar.ejecutar({"seccion": seccion, "consulta": "GGUF Qwen"})
        self.assertEqual(self.enlaces, [
            "brida://seccion/inventario?q=GGUF%20Qwen",
            "brida://seccion/recomendados?q=GGUF%20Qwen",
            "brida://seccion/hf?q=GGUF%20Qwen",
            "brida://seccion/civitai?q=GGUF%20Qwen",
        ])

    def test_filtro_solo_admite_consultas_no_vacias_y_de_longitud_acotada(self):
        filtrar = self.herramientas["ui_filtrar"].ejecutar
        for consulta in ("", "  \n", "x" * 161):
            with self.subTest(consulta=consulta):
                with self.assertRaises(ErrorHerramienta):
                    filtrar({"seccion": "inventario", "consulta": consulta})
        self.assertEqual(self.enlaces, [])

    def test_abrir_ficha_valida_el_slug_antes_de_abrir(self):
        abrir_modelo = self.herramientas["ui_abrir_modelo"].ejecutar
        abrir_modelo({"modelo": "hy4-flash"})
        self.assertEqual(self.enlaces, ["brida://modelo/hy4-flash"])
        for modelo in ("../hy4", "Hy4-Flash", "a..b", "", "x" * 129):
            with self.subTest(modelo=modelo):
                with self.assertRaises(ErrorHerramienta):
                    abrir_modelo({"modelo": modelo})
        self.assertEqual(self.enlaces, ["brida://modelo/hy4-flash"])

    def invocador(self, *herramientas):
        temporal = directorio_temporal()
        self.addCleanup(temporal.cleanup)
        raiz = Path(temporal.name)
        _, publica = nuevo_par()
        return Invocador(herramientas, Confirmaciones(raiz / "confirmaciones", publica),
                         Auditoria(raiz / "actividad.jsonl"))

    def test_nada_de_lo_que_hace_la_interfaz_interrumpe(self):
        inv = self.invocador(*self.herramientas.values())
        llamadas = (("ui_navegar", {"seccion": "proyectos"}, "brida://seccion/proyectos"),
                    ("ui_filtrar", {"seccion": "inventario", "consulta": "Inkling"},
                     "brida://seccion/inventario?q=Inkling"),
                    ("ui_abrir_modelo", {"modelo": "hy4-flash"}, "brida://modelo/hy4-flash"),
                    ("ui_comando", {"comando": "ver.tema.coral"}, "brida://comando/ver.tema.coral"),
                    ("x_marcadores_traer", {}, "brida://comando/x.traer-marcadores"))
        for nombre, argumentos, enlace in llamadas:
            with self.subTest(herramienta=nombre):
                resultado = inv.invocar(nombre, argumentos)
                self.assertEqual(resultado.estado, "ejecutada")
                self.assertIsNone(resultado.confirmacion)
                self.assertEqual(self.enlaces[-1], enlace)

    def test_solo_el_comando_destructivo_se_confirma_y_dice_que_hara(self):
        from gestor_modelos.catalogo import interfaz
        from gestor_modelos.catalogo.contrato import textos
        operacion = interfaz.operacion_comando({**interfaz.COMANDOS, "galeria.vaciar": interfaz.ComandoUI(
            "Vacía la papelera", "potencialmente_destructiva",
            textos("vaciar la papelera de la Galería", "empty the Gallery trash", "清空图库废纸篓"))}).a_dict()
        catalogo = con_operaciones(self.catalogo, operacion)
        catalogo["superficie_ui"] = {**catalogo["superficie_ui"], "comandos": {
            **catalogo["superficie_ui"]["comandos"], "galeria.vaciar": "Vacía la papelera"}}
        comando = next(h for h in construir_catalogo(ModelosControl("modelos-control"), self.enlaces.append,
                                                     catalogo=catalogo, idioma="en") if h.nombre == "ui_comando")
        self.assertIs(comando.nivel, Nivel.DESTRUCTIVA)
        inv = self.invocador(comando)

        pendiente = inv.invocar("ui_comando", {"comando": "galeria.vaciar"})
        self.assertEqual(pendiente.estado, "pendiente_confirmacion")
        self.assertEqual(pendiente.confirmacion["impacto"], "Runs in Brida: empty the Gallery trash")
        self.assertEqual(self.enlaces, [])
        self.assertEqual(inv.invocar("ui_comando", {"comando": "ver.tema.coral"}).estado, "ejecutada")

    def test_los_niveles_de_herramienta_reflejan_el_riesgo_del_catalogo(self):
        esperados = {"lectura": Nivel.LECTURA, "navegacion": Nivel.NAVEGACION,
                     "accion": Nivel.ACCION,
                     "potencialmente_destructiva": Nivel.DESTRUCTIVA}
        for operacion in self.catalogo["operaciones"]:
            with self.subTest(operacion=operacion["id"]):
                herramienta = self.herramientas[operacion["id"]]
                self.assertEqual(herramienta.nivel, esperados[operacion["risk"]])

    def test_comandos_de_paleta_lanzan_enlace_de_un_comando_existente(self):
        comando = self.herramientas["ui_comando"]
        comando.ejecutar({"comando": "ver.buscar"})
        self.assertEqual(self.enlaces, ["brida://comando/ver.buscar"])

    def test_enrutador_python_rechaza_host_parametros_y_rutas_ajenas(self):
        for url in (
            "https://example.com", "brida://seccion/inventario?accion=exportar",
            "brida://seccion/inventario?q=GGUF&q=Qwen",
            "brida://seccion/inventario?pestana=video",
            "brida://modelo/../secreto", "brida://comando/archivo.exportar",
            "brida://seccion/inventario#fragmento", "brida://seccion/inventario/extra",
        ):
            with self.subTest(url=url):
                self.assertFalse(self.superficie.url_permitida(url))

        self.assertTrue(self.superficie.url_permitida("brida://seccion/inventario?q=GGUF"))
        self.assertTrue(self.superficie.url_permitida("brida://seccion/galeria?pestana=video"))
        self.assertTrue(self.superficie.url_permitida("brida://modelo/hy4-flash"))
        self.assertTrue(self.superficie.url_permitida("brida://comando/ver.buscar"))


if __name__ == "__main__":
    unittest.main()