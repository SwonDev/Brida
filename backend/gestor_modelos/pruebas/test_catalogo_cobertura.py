"""Toda orden que la app puede lanzar tiene operación, o consta por qué no la tiene."""
from __future__ import annotations

import os
import re
import sys
import unittest
from functools import partial
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import (   # noqa: E402
    aceleracion_applesilicon, actualizaciones_elemento, app_api, busqueda_web, catalogo_operaciones as co, cua_cliente,
    explorar, gestion, identificar, imagenes_similares, mantenimiento_app, mejora_prompt, probar_modelo, servidor_motor_control,
    texto_estudio, unificada_control, voz_eleccion)
from gestor_modelos.catalogo import cobertura   # noqa: E402
from gestor_modelos.pruebas import test_app_ejecutar as guarda   # noqa: E402
from gestor_modelos.pruebas import test_app_ordenes_cli as ordenes   # noqa: E402
from gestor_modelos.pruebas.test_catalogo_operaciones import exigir_aislado   # noqa: E402


# Lo que admite cada orden en el campo de su entrada que decide qué hace.
ADMITE = {
    "gestion impacto --json-stdin operacion=<operación>": gestion.TIPOS,
    "gestion eliminar --json-stdin modo=<modo>": gestion.MODOS_ELIMINAR,
    "perfil-rendimiento --json-stdin accion=<acción>": app_api.ACCIONES_PERFIL,
    "aceleracion-applesilicon preparar --json-stdin accion=<acción>": aceleracion_applesilicon.ACCIONES,
    "aceleracion-applesilicon aplicar --json-stdin accion=<acción>": aceleracion_applesilicon.ACCIONES,
    "actualizaciones-elemento preparar --json-stdin accion=<acción>": actualizaciones_elemento.ACCIONES,
    "actualizaciones-elemento aplicar --json-stdin accion=<acción>": actualizaciones_elemento.ACCIONES,
    "servidor-motor confirmar --json-stdin accion=<acción>": servidor_motor_control.ACCIONES,
    "mac-control actuar --json-stdin accion=<acción>": cua_cliente._ACCIONES,
    "unificada arranque --json-stdin accion=<acción>": unificada_control.ACCIONES_ARRANQUE,
    "identificar importar --json-stdin accion=<acción>": identificar.ACCIONES,
    "modelo-probar --json-stdin accion=<acción>": probar_modelo.ACCIONES,
    "texto-estudio --json-stdin accion=<acción>": texto_estudio.ACCIONES,
    "busqueda-web --json-stdin operacion=<operación>": busqueda_web.OPERACIONES,
    "mejora-prompt --json-stdin operacion=<operación>": mejora_prompt.OPERACIONES,
    "explorar --json-stdin operacion=<operación>": explorar.OPERACIONES,
    "asistir --json-stdin tarea=<tarea>": app_api.TAREAS_B3,
    "voz-servicio elegir --json-stdin uso=<uso>": voz_eleccion.USOS,
    "imagenes-similares --json-stdin ambitos=<ámbito>": imagenes_similares.AMBITOS,
}


class CoberturaTests(unittest.TestCase):
    def setUp(self):
        exigir_aislado(self)
        tabla = {forma for forma, _ in guarda._cargar_cli(ordenes.CONTROL).ORDENES_APP}
        self.de_swift = {forma for _, forma in ordenes._variantes_swift(guarda._ruta_orden_backend())}
        self.ordenes = tabla | self.de_swift

    def test_cada_orden_de_la_app_esta_clasificada_una_sola_vez(self):
        self.assertGreater(len(self.de_swift), 140, "no se leyeron las órdenes de Swift")
        self.assertEqual(cobertura.derivas(self.ordenes, co.CATALOGO), [])

    def test_cada_orden_de_la_barra_tiene_operacion_o_consta_por_que_no(self):
        """Las acciones del menú están en `AccionBarra`; otras las lanza el ejecutor con `correr([…])`."""
        fuentes = Path(guarda._ruta_orden_backend()).parents[3] / "BarraBrida/Sources"
        acciones = re.findall(r'(?:return|map \{) \[("[^\]]+)\]', (fuentes / "BarraBrida/AccionBarra.swift").read_text("utf-8"))
        directas = [lista for ruta in fuentes.rglob("*.swift")
                    for lista in re.findall(r'correr\(\[("[^\]]+)\]', ruta.read_text("utf-8"))]
        self.assertGreater(len(acciones), 25, "no se leyeron las órdenes de la barra")
        self.assertGreater(len(directas), 3, "no se leyeron las que lanza el ejecutor")
        ordenes_barra = {tuple(parte.strip('"') if parte.startswith('"') else "<v>" for parte in lista.split(", "))
                         for lista in (*acciones, *directas)}
        self.assertEqual(cobertura.derivas_barra(ordenes_barra, co.CATALOGO), [])
        self.assertEqual(cobertura.derivas_barra(ordenes_barra | {("hibernar",)}, co.CATALOGO),
                         ["«hibernar» la lanza la barra y no tiene operación"])
        sin_vaciar = [op for op in co.CATALOGO if op.id != "memoria_vaciar"]
        self.assertEqual(cobertura.derivas_barra(ordenes_barra, sin_vaciar),
                         ["«liberar --todos» la lanza la barra y no tiene operación"])

    def test_cada_accion_sobre_lo_que_guarda_la_persona_tiene_herramienta(self):
        """`brida-app personal` vive en Swift: sus acciones se leen de allí y se cruzan con las que ofrece el catálogo."""
        carpeta = Path(guarda._ruta_orden_backend()).parents[2] / "GestorModelos/OrdenesApp"
        cosas = re.search(r"enum Cosa: .*?case ([^\n]+)", (carpeta / "OrdenPersonal.swift").read_text("utf-8"), re.S)
        fuente = (carpeta / "OrdenPersonal+Cosas.swift").read_text("utf-8")
        de_swift = set()
        for cosa in cosas[1].split(", "):
            cuerpo = re.search(rf"enum Accion{cosa.capitalize()}: [^{{]+\{{(.*?)\}}", fuente, re.S)[1]
            for caso in ",".join(re.findall(r"case ([^\n]+)", cuerpo)).split(","):
                nombre, _, valor = caso.partition("=")
                de_swift.add((cosa, valor.strip().strip('"') or nombre.strip()))
        self.assertGreater(len(de_swift), 35, "no se leyeron las acciones de Swift")
        ofrecidas, vistas = set(), set()
        for op in co.CATALOGO:
            if (op.orden_cli or ())[:2] != ("brida-app", "personal"):
                continue
            entrada = op.ejecucion.entrada
            if op.riesgo == "lectura":
                vistas |= set(entrada["que"]["cases"].values())
                continue
            self.assertEqual({**op.ejecucion.preparar.entrada, "huella": "{preparado.huella}"}, entrada, op.id)
            acciones = op.entrada["properties"].get("accion", {}).get("enum", [entrada["accion"]])
            ofrecidas |= {(entrada["que"], accion) for accion in acciones}
        self.assertEqual(ofrecidas, de_swift)
        self.assertEqual(vistas, {cosa for cosa, _ in de_swift})

    def test_cada_campo_que_admite_la_orden_personal_se_puede_pedir(self):
        fuente = (Path(guarda._ruta_orden_backend()).parents[2] / "GestorModelos/OrdenesApp/OrdenPersonal.swift").read_text("utf-8")
        pedido = re.search(r"struct Pedido: Codable \{(.*?)\n    \}", fuente, re.S)[1]
        campos = set(re.findall(r"(?:let|var) (\w+):", pedido))
        self.assertGreater(len(campos), 20, "no se leyeron los campos de Swift")
        dichos = {campo for op in co.CATALOGO if (op.orden_cli or ())[:2] == ("brida-app", "personal")
                  for campo in op.ejecucion.entrada}
        self.assertEqual(dichos, campos)

    def test_no_queda_ninguna_orden_sin_operacion(self):
        self.assertEqual(cobertura.PENDIENTES, {})

    def test_cada_tipo_de_trabajo_de_mantenimiento_tiene_su_operacion(self):
        iniciar = {("mantenimiento", "iniciar"), ("trabajo", "iniciar")}
        tipos = {op.ejecucion.entrada["tipo"]: op.id for op in co.CATALOGO if (op.orden_cli or ())[1:3] in iniciar}
        self.assertEqual({**tipos, "benchmark": "benchmark_lanzar"}, {
            "verificar_modelo": "modelo_verificar", "refrescar_recomendaciones": "loras_actualizar",
            "verificar_duplicados": "duplicados_comprobar", "probar_pendientes": "modelos_pendientes_probar",
            "benchmark": "benchmark_lanzar"})
        self.assertEqual(set(tipos) | {"benchmark"}, set(mantenimiento_app.TIPOS))

    def test_una_orden_nueva_sin_clasificar_falla(self):
        fallos = cobertura.derivas(self.ordenes | {("capacidad", "exportar", "<ruta>")}, co.CATALOGO)
        self.assertEqual(fallos, ["«capacidad exportar <v>» no tiene operación ni figura como pendiente o excluida"])

    def test_una_pendiente_que_ya_tiene_operacion_falla(self):
        pendientes = {**cobertura.PENDIENTES, "Motivo escrito para la prueba.": "base estado --json"}
        self.assertEqual(cobertura.derivas(self.ordenes, co.CATALOGO, pendientes=pendientes),
                         ["«base estado --json» ya la cubre base_estado: quítala de la lista"])

    def test_una_orden_gemela_queda_cubierta_con_la_otra_y_solo_mientras_exista(self):
        gemelas = {"base resumen --json": "base estado --json"}
        ordenes_app = {("base", "estado", "--json"), ("base", "resumen", "--json")}
        derivas = partial(cobertura.derivas, catalogo=co.CATALOGO, pendientes={}, excluidas={}, valores={})
        self.assertEqual(derivas(ordenes_app, gemelas=gemelas), [])
        self.assertEqual(len(derivas(ordenes_app, gemelas={})), 1)
        self.assertIn("ya no la lanza la app: quítala de las gemelas",
                      derivas({("base", "resumen", "--json")}, gemelas=gemelas)[0])
        sin_cubrir = {"base resumen --json": "medir algo --json"}
        self.assertIn("«medir algo --json» no tiene operación ni figura como pendiente o excluida",
                      derivas(ordenes_app | {("medir", "algo", "--json")}, gemelas=sin_cubrir))

    def test_cubrir_un_solo_valor_no_cubre_la_orden_general(self):
        sin_general = [op for op in co.CATALOGO if op.id != "modelo_retencion"]
        self.assertIn("modelo_mantener", {op.id for op in sin_general})
        self.assertEqual(cobertura.derivas(self.ordenes, sin_general),
                         ["«retencion <v> <v> <v>» no tiene operación ni figura como pendiente o excluida"])

    def test_los_valores_que_son_ordenes_distintas_se_cubren_uno_a_uno(self):
        sin_mover = [op for op in co.CATALOGO if op.id != "modelo_mover"]
        self.assertEqual(cobertura.derivas(self.ordenes, sin_mover), [
            f"«gestion {orden}» no tiene operación ni figura como pendiente o excluida"
            for orden in ("impacto --json-stdin operacion=mover", "mover --json-stdin")])
        fallos = cobertura.derivas(self.ordenes, co.CATALOGO,
                                   valores={**cobertura.VALORES, "orden retirada <valor>": "uno dos"})
        self.assertEqual(fallos, ["«orden retirada <valor>» ya no la lanza la app: quita sus valores"])

    def test_las_acciones_que_van_en_la_entrada_son_las_que_admite_cada_orden(self):
        con_campo = {orden: set(lista.split()) for orden, lista in cobertura.VALORES.items() if "=<" in orden}
        self.assertEqual(con_campo, {orden: set(valores) for orden, valores in ADMITE.items()})

    def test_una_accion_de_la_entrada_sin_operacion_falla(self):
        sin_aprendizaje = [op for op in co.CATALOGO if op.id != "aprendizaje_cambiar"]
        self.assertEqual(cobertura.derivas(self.ordenes, sin_aprendizaje), [
            f"«perfil-rendimiento --json-stdin accion={accion}» no tiene operación ni figura como pendiente o excluida"
            for accion in ("deshacer", "excluir", "incluir")])

    def test_ninguna_orden_elige_accion_en_su_entrada_sin_constar_en_la_cobertura(self):
        campos = ("accion", "operacion", "tarea")
        repartidas = {cobertura.normal(orden.split()[:-1]) for orden in ADMITE}
        eligen = {forma[1:-1] for op in co.CATALOGO for campo in campos for forma in op.formas_con(campo)}
        self.assertGreater(len(eligen), 10)
        self.assertEqual(eligen & {cobertura.normal(forma) for forma in self.ordenes} - repartidas, set())

    def test_una_lista_vieja_repetida_o_sin_motivo_falla(self):
        casos = {
            "ya no la lanza la app": {"Orden que la app retiró hace tiempo.": "orden retirada"},
            "clasificada dos veces": {"Ya figura como excluida más abajo.": "firma estado --json"},
            "no explica por qué falta": {"Pendiente.": "orden retirada"},
        }
        for motivo, extra in casos.items():
            with self.subTest(motivo=motivo):
                fallos = cobertura.derivas(self.ordenes, co.CATALOGO,
                                           pendientes={**cobertura.PENDIENTES, **extra})
                self.assertTrue(any(motivo in fallo for fallo in fallos), fallos)

    def test_lo_que_la_app_hace_sin_el_backend_tiene_operacion_o_motivo(self):
        fuentes = Path(guarda._ruta_orden_backend()).parents[2]
        con_efecto = {ruta.stem for ruta in fuentes.glob("GestorModelos*/**/*.swift")
                      if any(cobertura.EFECTO_APP.search(linea) for linea in ruta.read_text("utf-8").splitlines()
                             if not linea.lstrip().startswith("//"))}
        self.assertGreater(len(con_efecto), 60, "no se leyeron las fuentes de la app")
        self.assertEqual(cobertura.derivas_app(con_efecto, co.CATALOGO), [])
        for motivo in cobertura.SOLO_APP:
            self.assertGreater(len(motivo.split()), 6, motivo)

        self.assertEqual(cobertura.derivas_app(con_efecto | {"AccionNueva"}, co.CATALOGO),
                         ["«AccionNueva» actúa sin el backend: dale una operación o di por qué no la tiene"])
        sin_harnesses = [operacion for operacion in co.CATALOGO if operacion.id != "harness_conectar"]
        self.assertEqual(cobertura.derivas_app(con_efecto, sin_harnesses),
                         ["«harness_conectar» no es una operación del catálogo"])
        self.assertEqual(cobertura.derivas_app(con_efecto - {"InstaladorHarness"}, co.CATALOGO),
                         ["«InstaladorHarness» ya no actúa por su cuenta: quítalo de la lista"])


if __name__ == "__main__":
    unittest.main()
