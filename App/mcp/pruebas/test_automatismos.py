# portabilidad: fixture sintético — planes y trabajos inventados
"""Automatismos: qué enseña cada plan, qué se pide a la persona y qué orden sale con lo preparado."""

from __future__ import annotations

import json
import unittest
from pathlib import Path

from brida_mcp import contrato
from brida_mcp.nucleo import validar_argumentos

from .ayudas import catalogo_backend

RESPUESTAS = Path(__file__).resolve().parents[3] / "App/Tests/GestorModelosTests/Fixtures"
PLAN = {"estado": "listo", "plan_id": "0123456789abcdef", "huella": "sha256:aa", "bytes": {"descarga": 3_000_000_000},
        "pendientes": [{"id": "motor:comfyui", "bytes": 0}, {"id": "modelo:hf:autor/base", "bytes": 3_000_000_000}],
        "sin_cambios": None, "error": None}


class Automatismos(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.operaciones = {operacion["id"]: operacion for operacion in catalogo_backend()["operaciones"]}

    def valores(self, id_operacion: str, **argumentos) -> dict:
        return contrato.con_predeterminados(self.operaciones[id_operacion]["inputSchema"], argumentos)

    def orden(self, id_operacion: str, fase: str = "execution", preparado: dict | None = None, **argumentos):
        """Los argumentos y la entrada con que se lanza una de las dos fases."""
        ejecucion = self.operaciones[id_operacion]["execution"]
        valores = self.valores(id_operacion, **argumentos)
        if preparado is not None:
            valores |= {"preparado": preparado, "confirmacion": {"confirmado": True}}
        datos = ejecucion if fase == "execution" else ejecucion["prepare"]
        argv = contrato.construir_argv(self.operaciones[id_operacion], datos, valores)
        return argv, contrato.rellenar(contrato.elegir(datos["stdin"], valores), valores)

    def preparada(self, id_operacion: str, crudo: dict) -> dict:
        return contrato.vista_completa(self.operaciones[id_operacion]["execution"]["prepare"]["view"], crudo)

    def test_un_servidor_suelto_se_ve_sin_su_linea_de_ordenes(self):
        """La escribió otro programa: puede llevar una clave o una ruta personal."""
        orden = "/opt/otro/llama-server --api-key secreto-inventado"
        suelto = {"pid": 4321, "ram_gib": 7.4, "puertos": [8080], "programa": "llama-server", "modelo": "grande.gguf", "de_brida": False}
        vista = self.operaciones["procesos_sueltos_ver"]["execution"]["view"]
        visto = contrato.aplicar_vista(vista, {"otros_programas": [{**suelto, "orden": orden}], "sueltos": [{"pid": 4321, "orden": orden}], "error": None}, {})
        self.assertEqual(visto["elementos"][0]["pid"], 4321)
        self.assertNotIn("secreto-inventado", json.dumps(visto))
        self.assertNotIn("/opt/otro", json.dumps(visto))
        self.assertEqual(visto["elementos"][0]["programa"], "llama-server")   # el nombre sí: dice de quién es la memoria

    def test_actualizar_deshacer_o_encender_es_de_runtimes_y_nodos_y_lo_demas_de_cualquiera(self):
        """Un motor y un modelo se actualizan con su propia operación, que pide otra firma; su historial sí se ve aquí."""
        casos = {"componente_actualizar": {"clase": "runtime"}, "componente_volver": {}, "nodo_encender": {"encendido": True},
                 "componentes_ver": {"que": "historial"}, "componente_cancelar": {}}
        for operacion, resto in casos.items():
            de_todos = operacion in ("componentes_ver", "componente_cancelar")
            for elemento, admitido in (("runtime:mlx", True), ("nodo:nodo-x", True), ("motor:llamacpp", de_todos),
                                       ("modelo:modelo-a", de_todos), ("otro:x", False)):
                with self.subTest(operacion=operacion, elemento=elemento):
                    error = validar_argumentos(self.operaciones[operacion]["inputSchema"], {"elemento": elemento, **resto})
                    self.assertEqual(error is None, admitido)

    def test_lo_que_falta_y_su_tamano_se_leen_antes_de_aprobar(self):
        for id_operacion, argumentos in (("autopiloto_instalar", {}), ("autopiloto_reparar", {"causa": "faltante"})):
            aprobacion = self.operaciones[id_operacion]["approval"]
            for idioma in ("es", "en", "zh-Hans"):
                with self.subTest(operacion=id_operacion, idioma=idioma):
                    texto = contrato.redactar_aprobacion(
                        aprobacion, "effect", idioma, self.valores(id_operacion, tipo="motor", id="comfyui", **argumentos),
                        self.preparada(id_operacion, PLAN))
                    for esperado in ("motor:comfyui", "modelo:hf:autor/base", contrato.tamano(3_000_000_000)):
                        self.assertIn(esperado, texto)

    def test_un_plan_sin_nada_que_instalar_no_se_ejecuta(self):
        nada = {**PLAN, "pendientes": [], "sin_cambios": "a «comfyui» no le falta nada"}
        self.assertEqual(contrato.rechazo(self.preparada("autopiloto_instalar", nada)), nada["sin_cambios"])
        self.assertIsNone(contrato.rechazo(self.preparada("autopiloto_instalar", PLAN)))

    def test_aceptada_la_licencia_se_vuelve_a_comprobar_el_acceso(self):
        for aceptada, verbo in ((False, "plan"), (True, "reintentar")):
            argv, entrada = self.orden("autopiloto_instalar", "prepare", tipo="motor", id="comfyui",
                                       licencia_aceptada=aceptada)
            self.assertEqual(argv[-2:], [verbo, "--json-stdin"])
            self.assertEqual(entrada["objetivo"], {"tipo": "motor", "id": "comfyui"})

    def test_mover_los_motores_no_sirve_para_instalar_sin_aprobacion(self):
        fila = {"plan_id": PLAN["plan_id"], "huella": "sha256:aa", "estado": "listo", "vigente": True}
        self.assertIsNone(self.operaciones["mudanza_hacer"].get("approval"))
        _, entrada = self.orden("mudanza_hacer", preparado={"elemento": fila}, plan=PLAN["plan_id"])
        self.assertEqual((entrada["tipo"], entrada["huella"]), ("migracion", "sha256:aa"))

    def test_solo_actualizarse_solo_lleva_firma_y_pregunta(self):
        pregunta = lambda id_, **a: contrato.pide_aprobacion(self.operaciones[id_]["approval"], self.valores(id_, **a))
        self.assertTrue(pregunta("componente_automatico", elemento="runtime:mlx"))
        self.assertTrue(pregunta("motores_integrar_solos", activar=True))
        self.assertFalse(pregunta("motores_integrar_solos", activar=False))
        self.assertTrue(pregunta("actualizacion_automatica_cambiar", categoria="nodo", activar=True))
        self.assertFalse(pregunta("actualizacion_automatica_cambiar", categoria="nodo", activar=False))
        for canal in ("estable", "beta", "fijado"):
            _, orden = self.orden("componente_canal", elemento="runtime:mlx", canal=canal)
            self.assertIs(orden["automatico"], False, "elegir canal no reactiva las actualizaciones sin aprobarlo")
        _, fijado = self.orden("componente_canal", elemento="motor:llamacpp", canal="fijado", version="b7000")
        self.assertEqual(fijado, {"version_contrato": 1, "elemento": "motor:llamacpp", "canal": "fijado",
                                  "fijada": "b7000", "automatico": False})
        _, nodos = self.orden("actualizacion_automatica_cambiar", categoria="nodo", activar=False)
        self.assertEqual(nodos["categorias"], {"nodo": False})

    def test_lo_que_brida_ajusta_sola_se_ve_y_se_deshace_sin_preguntar(self):
        informe = {"motores": {"modelo-a": {"motor": "omlx", "nombre": "oMLX", "por_que": "es el más rápido aquí",
                                            "capacidades": [{"capacidad": "texto", "estado": "probada"},
                                                            {"capacidad": "vision", "estado": "fallida"}]}},
                   "autoajuste": {"modelos": [{"id": "modelo-a", "campo": "contexto", "motivo": "no cabía",
                                               "medida": None}], "historial": [], "excluidos": ["modelo-b"]}}
        ver, cambiar = self.operaciones["aprendizaje_ver"], self.operaciones["aprendizaje_cambiar"]
        vista = lambda que: contrato.vista_completa(
            contrato.elegir(ver["execution"]["view"], self.valores("aprendizaje_ver", **que)), informe)
        self.assertEqual(vista({}), self.preparada("aprendizaje_cambiar", informe))
        self.assertEqual(vista({})["no_se_ajustan"], "modelo-b")
        self.assertIn({"modelo": "modelo-a", "motor": "oMLX", "por_que": "es el más rápido aquí", "texto": "probada",
                       "vision": "fallida"}, next(v for v in vista({"que": "motores"}).values() if isinstance(v, list)))
        self.assertNotIn("approval", cambiar, "se puede volver a permitir: lo firma la app")
        for cambio, accion in (("deshacer", "deshacer"), ("prohibir", "excluir"), ("permitir", "incluir")):
            argv, entrada = self.orden("aprendizaje_cambiar", modelo="modelo-a", cambio=cambio)
            self.assertEqual(argv[-2:], ["perfil-rendimiento", "--json-stdin"])
            self.assertEqual(entrada, {"version_contrato": 1, "modelo": "modelo-a", "accion": accion})

    def test_los_harnesses_se_leen_sin_procesos_ni_rutas(self):
        crudo = json.loads((RESPUESTAS / "harnesses_exito.json").read_text(encoding="utf-8"))
        pagina = contrato.aplicar_vista(self.operaciones["harnesses_ver"]["execution"]["view"], crudo, {})
        self.assertEqual([fila["id"] for fila in pagina["elementos"]], [i["id"] for i in crudo["instancias"]])
        for fila in pagina["elementos"]:
            self.assertFalse({"pid", "socket", "log", "pid_archivo", "puerto"} & set(fila))

    def test_los_loras_nuevos_se_pueden_pedir_por_su_recurso(self):
        crudo = {"candidatos": [], "radar_loras": {"estado": "ok", "capturado": "2026-12-20 10:00", "items": [
            {"id": "11", "revision": "2233", "nombre": "Acuarela", "base_models": ["Krea 2"], "bytes_total": 5}]}}
        operacion = self.operaciones["modelos_recomendados"]
        valores = self.valores("modelos_recomendados", que="loras")
        pagina = contrato.aplicar_vista(contrato.elegir(operacion["execution"]["view"], valores), crudo, valores)
        self.assertEqual((pagina["mirado"], pagina["aviso"]), ("2026-12-20 10:00", contrato.AVISO_AJENO))
        self.assertRegex(pagina["elementos"][0]["recurso"],
                         self.operaciones["modelo_descargar"]["inputSchema"]["properties"]["recurso"]["pattern"])


if __name__ == "__main__":
    unittest.main()
