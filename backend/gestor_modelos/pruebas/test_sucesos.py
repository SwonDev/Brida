"""Cada suceso de Actividad dice qué pasó, a qué y cómo acabó, en una frase y en los tres idiomas."""
# portabilidad: fixture sintético — modelos, motores y trabajos inventados
import json
import os
import re
import unittest
from unittest import mock

from gestor_modelos import firmas_nucleo, generaciones, idioma, idioma_sucesos, operaciones, sucesos

FIXTURE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "fixtures_prueba", "sucesos_motores.json")
# Lo que nunca debe leer la persona: nombres internos con punto o guion bajo, «algo: resultado» y huecos sin rellenar.
CRUDO = re.compile(r"[a-z]+\.[a-z]+\b|_|: (completado|fallido|aplicado|cancelado)|[{}]|None")


class Sucesos(unittest.TestCase):
    def setUp(self):
        parche = mock.patch.object(idioma, "resolver", lambda *_a: "es")
        parche.start()
        self.addCleanup(parche.stop)

    def _frase(self, tipo, estado="completado", **meta):
        with mock.patch.object(operaciones, "_reversible_motor", lambda _t: None), \
                mock.patch.object(operaciones, "_reversible_actualizacion", lambda _t: None):
            return operaciones._desde_trabajo({"id": "a", "tipo": tipo, "estado": estado, "meta": meta}, {})["frase"]

    def test_cada_motor_con_lo_que_le_paso(self):
        with open(FIXTURE, encoding="utf-8") as f:
            casos = json.load(f)
        for caso in casos:
            with self.subTest(caso["resultado"]):
                self.assertEqual(sucesos.motor("Tal", caso["resultado"]), caso["frase"])

    def test_cada_tipo_de_trabajo_tiene_su_frase_acabe_como_acabe(self):
        for tipo in (*operaciones.TIPO_TRABAJO, "almacenamiento", "carga_modelo", "calibrar_memoria", "indexar_documentos",
                     "indexar_artefactos", "importar", "convertir_modelo", "entrenamiento-lora", "ejecutar_modelo"):
            for estado in ("completado", "fallido", "cancelado", "en_curso", "preparado"):
                with self.subTest(tipo=tipo, estado=estado):
                    frase = self._frase(tipo, estado)
                    self.assertRegex(frase, r"^[A-ZÁÉÍÓÚ].*\.$")
                    self.assertNotRegex(frase, CRUDO)
                    self.assertNotIn("una tarea de Brida", frase, "sin frase propia")

    def test_una_comparativa_programada_dice_que_se_va_a_hacer_y_con_que_modelos(self):
        from gestor_modelos import estado
        texto = "Comparativa programada para tal-7b, cual-3b: llamacpp b2. Se ejecutará en la próxima ventana ociosa."
        with mock.patch.object(estado, "nombre_dicho", str.upper):
            self.assertEqual(sucesos.aviso("comparativa:programada:llamacpp:2026-12-25", texto),
                             "Brida va a comparar los motores de CUAL-3B, TAL-7B cuando no estés usando el Mac, "
                             "para quedarse con el que mejor vaya.")
            self.assertIsNone(sucesos.aviso("comparativa:programada:x", "otra cosa"))

    def test_lo_que_acabo_sustituye_a_su_en_marcha(self):
        def trabajo(ident, estado, minuto, pid=None, tipo="almacenamiento", **meta):
            return {"id": ident, "tipo": tipo, "estado": estado, "actualizado": 1_800_000_000 + 60 * minuto, "pid": pid, "meta": meta}
        muertos, vivos = {11, 12, 13, 14}, {21}
        registro = [trabajo("a", "cancelando", 1, 11), trabajo("b", "en_curso", 1, 12), trabajo("c", "completado", 2, 13),
                    trabajo("d", "en_curso", 3, 21), trabajo("e", "cancelando", 4, 14),
                    # Otro tipo de trabajo que sí acabó no tapa lo que se quedó a medias.
                    trabajo("f", "en_curso", 1, 11, tipo="benchmark", modelo="uno"),
                    trabajo("g", "completado", 2, 13, tipo="benchmark", modelo="dos"),
                    # Todavía no lo ha cogido ningún proceso: sigue pendiente.
                    trabajo("h", "preparado", 1)]
        self.assertFalse(muertos & vivos)
        doble = mock.Mock(listar=lambda: registro, vivo=lambda t: t["pid"] in vivos)
        entradas = {e["job_id"]: e["resultado"] for e in operaciones.historial(trabajos_mod=doble)["entradas"] if e["fuente"] == "trabajo"}
        self.assertEqual(entradas, {"c": "completado", "d": "en_curso", "e": "cancelado", "f": "cancelado", "g": "completado",
                                    "h": "en_curso"})

    def test_dice_de_que_habla_y_como_acabo(self):
        self.assertEqual(self._frase("instalar_motor", motor="mflux", version="0.25.0"), "Se instaló MFLUX 0.25.0.")
        self.assertEqual(self._frase("instalar_motor", "fallido", motor="mflux", version="0.25.0"), "No se pudo instalar MFLUX 0.25.0.")
        self.assertEqual(self._frase("carga_modelo", accion="liberar", modelo="modelo-7b"), "Se apagó Modelo 7B.")
        self.assertEqual(self._frase("generar", "cancelado", receta={"tipo": "video", "modelo": {"id": "carpeta/pintor_7b_fp16.safetensors"}}),
                         "Se canceló antes de crear un vídeo con Pintor 7B.")
        self.assertEqual(self._frase("generar", receta={"tipo": "3d", "motor_id": "idol-sdk"}), "Se creó un objeto 3D con Idol.")

    def test_el_nombre_va_sin_partes_ni_revisiones(self):
        self.assertEqual(sucesos.de_que("descarga", "Q4/Pintor-7B-Q4-00001-of-00002.gguf"), sucesos.de_que("descarga", "Q4/Pintor-7B-Q4.gguf"))
        self.assertEqual(sucesos.de_que("generacion", "hf:org/Voz-82M@" + "a1" * 20), sucesos.de_que("generacion", "hf:org/Voz-82M"))

    def test_un_permiso_no_ensena_el_nombre_interno_de_la_accion(self):
        self.assertEqual(sucesos.autorizacion("motor.instalar"), "Se dio permiso para instalar un motor.")
        for accion in (*firmas_nucleo.ACCIONES_OPERADOR, None):
            self.assertNotRegex(sucesos.autorizacion(accion), CRUDO)

    def test_una_limpieza_cuenta_lo_que_quito_y_no_lo_que_se_eligio(self):
        def frase(borrados, procesado):
            fila = {"fuente": "limpieza", "operacion_id": "a", "modo": "definitivo", "fecha": "2026-12-24 10:00:00", "borrados": borrados,
                    "cotejo": {"anunciado": 41_000_000_000, "procesado": procesado}}
            with mock.patch.object(operaciones, "_jsonl", lambda *_a, **_k: [fila]):
                return next(e["frase"] for e in operaciones.historial()["entradas"] if e["fuente"] == "limpieza")
        self.assertRegex(frase([{"id": "1", "ruta": "/x"}], 2_000_000_000), r"^Se borraron 2.GB que sobraban\.$")
        self.assertEqual(frase([], 0), "No se pudo limpiar los archivos que sobran.")

    def test_el_historial_cuenta_tambien_las_creaciones_borradas(self):
        fila = {"fuente": generaciones.FUENTE_BORRADO, "operacion_id": "a", "fecha": "2026-12-24 10:00:00",
                "borrados": [{"job_id": "1", "tipo": "imagen", "bytes": 5}, {"job_id": "2", "tipo": "video", "bytes": 5}]}
        with mock.patch.object(operaciones, "_jsonl", lambda *_a, **_k: [fila]), \
                mock.patch.object(generaciones, "_en_papelera", lambda _b: (False, None)):
            self.assertEqual(generaciones.historial()[0]["frase"], "2 creaciones tuyas fueron a la papelera.")

    def test_todas_las_frases_estan_en_los_tres_idiomas_con_los_mismos_datos(self):
        for clave, textos in idioma_sucesos.TEXTOS.items():
            self.assertEqual(set(textos), set(idioma.IDIOMAS), clave)
            datos = [sorted(re.findall(r"{(\w+)}", t)) for t in textos.values()]
            self.assertEqual(datos[0], datos[1], clave)
            self.assertEqual(datos[0], datos[2], clave)


if __name__ == "__main__":
    unittest.main()
