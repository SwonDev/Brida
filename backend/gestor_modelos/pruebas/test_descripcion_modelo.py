import contextlib
import io
import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import app_api, descripcion_modelo, mejora_prompt, rutas


class CacheMemoria:
    def __init__(self):
        self.valores = {}

    def leer(self, clave):
        return self.valores.get(clave)

    def guardar(self, clave, valor):
        self.valores[clave] = valor


class DescripcionModeloTests(unittest.TestCase):
    def setUp(self):
        self.ruta_bloqueo = f"{rutas.PRUEBA}/inv-desc-{self._testMethodName}.lock"

    def entrada(self, **cambios):
        datos = {
            "version_contrato": 1,
            "operacion": "describir_modelo",
            "id": "hf:equipo/atlas",
            "nombre": "Atlas",
            "tarjeta": {
                "descripcion": "Modelo de lenguaje de 7B parámetros para programación local.",
                "arquitectura": "LlamaForCausalLM",
                "uso": "Completar y explicar código en español.",
                "licencia": "Apache-2.0",
                "memoria": "Pesos: 4,2 GB en Q4_K_M.",
            },
        }
        datos.update(cambios)
        return datos

    @staticmethod
    def respuesta_valida(_tarea, _pregunta, validar, **_opciones):
        propuesta = {
            "resumen": {"texto": "Atlas es un modelo de lenguaje para código.",
                        "evidencia": "Modelo de lenguaje de 7B parámetros para programación local."},
            "uso": {"texto": "Sirve para completar y explicar código.",
                    "evidencia": "Completar y explicar código en español."},
            "puntos_fuertes": [],
            "limites": [],
        }
        return validar(propuesta)

    def test_una_ficha_de_mas_de_64_kib_se_recorta_y_se_describe(self):
        relleno = " ".join(f"palabra{i}" for i in range(20000))
        self.assertGreater(len(relleno.encode("utf-8")), 64 * 1024)
        datos = self.entrada()
        datos["tarjeta"]["model_card_markdown"] = "Modelo de lenguaje de 7B parámetros para programación local. " + relleno
        del datos["tarjeta"]["descripcion"]
        preguntas = []

        def consultar(tarea, pregunta, validar, **opciones):
            preguntas.append(pregunta)
            return self.respuesta_valida(tarea, pregunta, validar)

        resultado = descripcion_modelo.operar(datos, consultar=consultar, cache=CacheMemoria(),
                                              ruta_bloqueo=self.ruta_bloqueo)
        self.assertEqual(resultado["estado"], "ok")
        self.assertEqual(len(preguntas), 1)
        self.assertLess(len(preguntas[0]), 40000)  # cada campo se recorta a 24 000 caracteres antes de enviarlo

    def test_una_ficha_absurdamente_grande_se_rechaza_sin_consultar_al_modelo(self):
        datos = self.entrada()
        datos["tarjeta"]["model_card_markdown"] = "x" * (descripcion_modelo.MAX_ENTRADA + 1)
        llamadas = []
        resultado = descripcion_modelo.operar(datos, consultar=lambda *a, **k: llamadas.append(a),
                                              cache=CacheMemoria(), ruta_bloqueo=self.ruta_bloqueo)
        self.assertEqual(resultado["estado"], "error")
        self.assertEqual(llamadas, [])

    def test_el_cli_deja_pasar_la_ficha_grande_de_describir_modelo_pero_no_otras_operaciones(self):
        datos = self.entrada()
        datos["tarjeta"]["model_card_markdown"] = "palabra " * 20000
        recibidas = []
        with mock.patch.object(descripcion_modelo, "operar", side_effect=lambda e, **k: recibidas.append(e) or {"estado": "ok"}):
            r = app_api.despachar(["mejora-prompt", "--json-stdin"], stdin=io.StringIO(json.dumps(datos)))
        self.assertEqual(r, {"estado": "ok"})
        self.assertGreater(len(recibidas[0]["tarjeta"]["model_card_markdown"]), 64 * 1024)
        otra = {"version_contrato": 1, "operacion": "mejorar", "modalidad": "imagen", "texto": "x" * (64 * 1024)}
        r = app_api.despachar(["mejora-prompt", "--json-stdin"], stdin=io.StringIO(json.dumps(otra)))
        self.assertEqual(r["error"]["codigo"], "entrada")
        self.assertIn("65536 bytes", r["error"]["mensaje"])

    def test_sin_fuente_verificable_no_consulta_el_modelo(self):
        llamadas = []
        datos = self.entrada(tarjeta={"licencia": "Apache-2.0"})

        resultado = descripcion_modelo.operar(
            datos, consultar=lambda *args, **kwargs: llamadas.append(args), cache=CacheMemoria(),
            ruta_bloqueo=self.ruta_bloqueo,
        )

        self.assertEqual("sin_datos", resultado["estado"])
        self.assertEqual([], llamadas)
        self.assertEqual("Apache-2.0", resultado["descripcion"]["licencia"])

    def _modelo_en_cache(self, readme: str | None = None, **spec) -> str:
        """Un modelo del catálogo con la forma de uno real: pesos en la caché y el nombre sin repositorio."""
        base = tempfile.mkdtemp(prefix="desc-local-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, base, True)
        snap = os.path.join(base, "hub", "models--equipo--Atlas-4bit", "snapshots", "abc")
        os.makedirs(snap)
        for nombre, texto in (("config.json", '{"architectures": ["AtlasForCausalLM"]}'), ("README.md", readme),
                              ("model.safetensors", "x")):
            if texto is not None:
                with open(os.path.join(snap, nombre), "w", encoding="utf-8") as f:
                    f.write(texto)
        catalogo = os.path.join(base, "catalogo.json")
        with open(catalogo, "w", encoding="utf-8") as f:
            json.dump({"modelos": {"atlas": {"motor_elegido": "vllm", "vision": True,
                                             "motores": {"vllm": {"pesos": snap, **spec}}}}}, f)
        parche = mock.patch.object(rutas, "CATALOGO", catalogo)
        parche.start()
        self.addCleanup(parche.stop)
        return snap

    def _describir(self, consultar=None, **tarjeta):
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}):
            return descripcion_modelo.operar(self.entrada(id="atlas", tarjeta=tarjeta), cache=CacheMemoria(),
                                             consultar=consultar or (lambda *a, **k: self.fail("no debía consultar")),
                                             ruta_bloqueo=self.ruta_bloqueo)

    def test_sin_red_ni_ficha_dice_que_es_y_para_que_sirve_por_sus_archivos(self):
        self._modelo_en_cache()
        resultado = self._describir()
        self.assertEqual("local", resultado["estado"])
        self.assertEqual("Modelo de lenguaje que también entiende imágenes.", resultado["descripcion"]["resumen"])
        self.assertIn("fotos", resultado["descripcion"]["uso"])
        self.assertEqual("AtlasForCausalLM", resultado["descripcion"]["arquitectura"])

    def test_sin_red_usa_la_ficha_que_vino_con_los_pesos(self):
        ficha = ("---\nlicense: mit\nbase_model:\n- equipo/Atlas\n---\n"
                 "Modelo de lenguaje de 7B parámetros para programación local.")
        self._modelo_en_cache(ficha)
        resultado = self._describir(consultar=self.respuesta_valida)
        self.assertEqual("ok", resultado["estado"])
        self.assertEqual("Atlas es un modelo de lenguaje para código.", resultado["descripcion"]["resumen"])
        self.assertEqual("mit", resultado["descripcion"]["licencia"])
        self.assertEqual(["equipo/Atlas"], resultado["bases"])

    def test_si_el_modelo_que_redacta_no_responde_queda_la_descripcion_local(self):
        self._modelo_en_cache("Una ficha cualquiera.")
        resultado = self._describir(consultar=lambda *a, **k: None)
        self.assertEqual("local", resultado["estado"])
        self.assertIsNotNone(resultado["descripcion"]["resumen"])

    def test_dice_con_que_borrador_y_proyector_funciona(self):
        snap = self._modelo_en_cache(draft="equipo/Atlas-borrador")
        with open(os.path.join(snap, "mmproj.gguf"), "w", encoding="utf-8") as f:
            f.write("x")
        self._modelo_en_cache(draft="equipo/Atlas-borrador", mmproj=os.path.join(snap, "mmproj.gguf"))
        piezas = {p["papel"]: p for p in self._describir()["piezas"]}
        self.assertEqual(("equipo/Atlas-borrador", False), (piezas["borrador"]["repo"], piezas["borrador"]["instalado"]))
        self.assertTrue(piezas["vision"]["instalado"])

    def test_la_modalidad_que_manda_la_app_describe_lo_que_no_esta_en_el_catalogo(self):
        resultado = self._describir(modalidades="video")
        self.assertEqual("Modelo que crea vídeo.", resultado["descripcion"]["resumen"])

    def test_la_orden_existente_llega_al_contrato_de_descripcion(self):
        entrada = self.entrada(tarjeta={"licencia": "Apache-2.0"})

        resultado = app_api.despachar(
            ["mejora-prompt", "--json-stdin"], stdin=io.StringIO(json.dumps(entrada))
        )

        self.assertEqual(1, resultado["version_contrato"])
        self.assertEqual("describir_modelo", resultado["operacion"])
        self.assertEqual("sin_datos", resultado["estado"])

    def test_afirma_solo_con_evidencia_literal_y_copia_licencia_y_memoria(self):
        resultado = descripcion_modelo.operar(
            self.entrada(), consultar=self.respuesta_valida, cache=CacheMemoria(),
            ruta_bloqueo=self.ruta_bloqueo,
        )

        self.assertEqual("ok", resultado["estado"])
        self.assertEqual("Atlas es un modelo de lenguaje para código.", resultado["descripcion"]["resumen"])
        self.assertEqual("Apache-2.0", resultado["descripcion"]["licencia"])
        self.assertEqual("Pesos: 4,2 GB en Q4_K_M.", resultado["descripcion"]["memoria"])

    def test_no_acepta_una_afirmacion_sin_evidencia_de_la_tarjeta(self):
        def inventada(_tarea, _pregunta, validar, **_opciones):
            return validar({"resumen": {"texto": "Supera a todos los modelos.",
                                        "evidencia": "es el mejor del mundo"}})

        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}, clear=False):
            resultado = descripcion_modelo.operar(
                self.entrada(), consultar=inventada, cache=CacheMemoria(),
                ruta_bloqueo=self.ruta_bloqueo,
            )

        self.assertEqual("sin_datos", resultado["estado"])
        self.assertEqual("There is no verifiable data to describe this model.", resultado["mensaje"])

    def test_el_esquema_del_prompt_es_json_valido(self):
        pregunta = descripcion_modelo._pregunta("Atlas", {"descripcion": "Modelo de lenguaje."}, codigo="es")
        contenido = pregunta.split("Devuelve solo JSON con este formato: ", 1)[1].split(". Datos:", 1)[0]

        esquema = json.loads(contenido)

        self.assertIn("resumen", esquema)
        self.assertIn("limites", esquema)

    def test_cli_localiza_la_descripcion_y_separa_la_cache_por_idioma(self):
        cache = CacheMemoria()
        preguntas = []

        def consultar(_tarea, pregunta, validar, **_opciones):
            preguntas.append(pregunta)
            if "in English" in pregunta:
                resumen = "Atlas is a language model for code."
            elif "简体中文" in pregunta:
                resumen = "Atlas 是一款代码语言模型。"
            else:
                resumen = "Atlas es un modelo de lenguaje para código."
            return validar({
                "resumen": {"texto": resumen,
                            "evidencia": "Modelo de lenguaje de 7B parámetros para programación local."},
                "uso": None,
                "puntos_fuertes": [],
                "limites": [],
            })

        with mock.patch.object(descripcion_modelo, "_cache_descripciones", return_value=cache), \
                mock.patch.object(descripcion_modelo.rutas, "exigir_nvme"), \
                mock.patch.object(descripcion_modelo, "_destino_en_volumen", return_value=True), \
                mock.patch.object(mejora_prompt, "_bloqueo_proceso",
                                 return_value=contextlib.nullcontext(True)), \
                mock.patch("gestor_modelos.agente.consultar", side_effect=consultar):
            resultados = []
            for codigo in ("es", "en", "zh-Hans"):
                with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}, clear=False):
                    resultados.append(app_api.despachar(
                        ["mejora-prompt", "--json-stdin"],
                        stdin=io.StringIO(json.dumps(self.entrada(), ensure_ascii=False)),
                    ))

        self.assertEqual(["ok", "ok", "ok"], [r["estado"] for r in resultados])
        self.assertEqual([
            "Atlas es un modelo de lenguaje para código.",
            "Atlas is a language model for code.",
            "Atlas 是一款代码语言模型。",
        ], [r["descripcion"]["resumen"] for r in resultados])
        self.assertEqual(3, len(preguntas))
        self.assertIn("Redacta en español", preguntas[0])
        self.assertIn("in English", preguntas[1])
        self.assertIn("简体中文", preguntas[2])

    def test_la_cache_vive_en_la_carpeta_de_caches_del_volumen_y_nunca_en_el_home_del_disco_interno(self):
        home = os.path.join(rutas.NVME_PRUEBAS, "home-interno-falso")  # HOME interno ficticio, fuera del volumen de prueba
        estado_en_home = os.path.join(home, ".local", "state", "modelos-motores")  # como fija hoy raices.json
        with mock.patch.object(rutas, "PRUEBA", ""), mock.patch.object(rutas, "ESTADO", estado_en_home), \
                mock.patch.object(rutas, "H_CANONICO", home):
            ruta = os.path.realpath(descripcion_modelo._cache_descripciones().ruta)

        self.assertEqual(os.path.join(os.path.realpath(rutas.NVME), "cache", "descripciones-modelos.sqlite"), ruta)
        self.assertNotEqual(home, os.path.commonpath((home, ruta)))  # nunca bajo el HOME del disco interno
        self.assertNotEqual(os.path.join(estado_en_home, "descripciones-modelos.sqlite"), ruta)

    def test_en_modo_prueba_la_cache_vive_en_el_sandbox_del_volumen(self):
        ruta = os.path.realpath(descripcion_modelo._cache_descripciones().ruta)

        if rutas.PRUEBA:
            self.assertTrue(ruta.startswith(os.path.realpath(rutas.PRUEBA) + os.sep))
            # El sandbox de pruebas vive dentro del repo (raíz de datos), así que cae legítimamente
            # bajo el HOME del disco interno; lo que nunca puede pasar es que la caché se escape del
            # sandbox o se cuele en el estado: una caché no es estado (contrato de _ruta_cache:
            # rutas.estado() apunta a la raíz «estado» y ahí no se escribe nada).
            estado = os.path.realpath(rutas.ESTADO)
            self.assertNotEqual(estado, os.path.commonpath((estado, ruta)))
        else:
            # Sin aislamiento, la caché vive en el volumen de modelos y nunca bajo el HOME del disco interno.
            home = os.path.realpath(rutas.H_CANONICO)
            self.assertNotEqual(home, os.path.commonpath((home, ruta)))

    def test_una_biblioteca_en_el_disco_interno_tambien_guarda_la_cache(self):
        home = os.path.join(rutas.NVME_PRUEBAS, "home-interno-falso")  # solo una ruta: no se crea nada
        volumen = os.path.join(home, "Biblioteca", "AI")
        with mock.patch.object(rutas, "PRUEBA", ""), mock.patch.object(rutas, "NVME", volumen), \
                mock.patch.object(rutas, "H_CANONICO", home), mock.patch.object(rutas, "_asegurar_raices", lambda: None):
            self.assertTrue(descripcion_modelo._destino_en_volumen(descripcion_modelo._ruta_cache()))
            self.assertFalse(descripcion_modelo._destino_en_volumen(os.path.join(home, "otra", "cache.sqlite")))

    def test_la_memoria_no_forma_parte_de_la_clave_y_se_superpone_al_acierto(self):
        cache = CacheMemoria()
        llamadas = []

        def generar(tarea, pregunta, validar, **opciones):
            llamadas.append(pregunta)
            return self.respuesta_valida(tarea, pregunta, validar, **opciones)

        primera = self.entrada()
        descripcion_modelo.operar(primera, consultar=generar, cache=cache, ruta_bloqueo=self.ruta_bloqueo)
        otra_memoria = self.entrada(tarjeta={**primera["tarjeta"], "memoria": "Pesos: 5,1 GB en Q4_K_M."})
        repetida = descripcion_modelo.operar(otra_memoria, consultar=generar, cache=cache,
                                             ruta_bloqueo=self.ruta_bloqueo)

        self.assertEqual(1, len(llamadas))
        self.assertEqual("en_cache", repetida["estado"])
        self.assertEqual("Pesos: 5,1 GB en Q4_K_M.", repetida["descripcion"]["memoria"])
        self.assertEqual("Atlas es un modelo de lenguaje para código.", repetida["descripcion"]["resumen"])

    def test_el_aviso_de_modelo_ocupado_no_nombra_un_modelo_concreto(self):
        with mock.patch.object(mejora_prompt, "_bloqueo_proceso", lambda _ruta: contextlib.nullcontext(False)):
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}, clear=False):
                resultado = descripcion_modelo.operar(self.entrada(), consultar=self.respuesta_valida,
                                                      cache=CacheMemoria(), ruta_bloqueo=self.ruta_bloqueo)

        self.assertEqual("ocupado", resultado["estado"])
        self.assertNotIn("Inkling", resultado["mensaje"])
        self.assertIn("modelo local", resultado["mensaje"])

    def test_el_cli_no_lee_la_ficha_completa_para_una_operacion_que_no_la_admite(self):
        class Contador(io.StringIO):
            leidos = 0

            def read(self, n=-1):
                texto = super().read(n)
                Contador.leidos += len(texto)
                return texto

        otra = {"version_contrato": 1, "operacion": "mejorar", "modalidad": "imagen", "texto": "x" * (300 * 1024)}
        r = app_api.despachar(["mejora-prompt", "--json-stdin"], stdin=Contador(json.dumps(otra)))

        self.assertEqual(r["error"]["codigo"], "entrada")
        self.assertIn("65536 bytes", r["error"]["mensaje"])
        self.assertLessEqual(Contador.leidos, 2 * (64 * 1024 + 1))

    def test_el_cli_admite_la_ficha_grande_aunque_cite_otra_operacion_en_su_texto(self):
        datos = self.entrada()
        datos["tarjeta"]["model_card_markdown"] = 'Ejemplo: {"operacion": "mejorar"} ' + "palabra " * 20000
        # La clave del sobre va después de la ficha: el lector tiene que seguir leyendo hasta verla.
        datos = {"tarjeta": datos["tarjeta"], **datos}
        recibidas = []
        with mock.patch.object(descripcion_modelo, "operar",
                               side_effect=lambda e, **k: recibidas.append(e) or {"estado": "ok"}):
            r = app_api.despachar(["mejora-prompt", "--json-stdin"], stdin=io.StringIO(json.dumps(datos)))

        self.assertEqual(r, {"estado": "ok"})
        self.assertEqual("describir_modelo", recibidas[0]["operacion"])
        self.assertGreater(len(recibidas[0]["tarjeta"]["model_card_markdown"]), 64 * 1024)

    def test_la_cache_se_invalida_cuando_cambia_la_tarjeta(self):
        cache = CacheMemoria()
        llamadas = []

        def generar(tarea, pregunta, validar, **opciones):
            llamadas.append(pregunta)
            return self.respuesta_valida(tarea, pregunta, validar, **opciones)

        primera = self.entrada()
        descripcion_modelo.operar(primera, consultar=generar, cache=cache,
                                  ruta_bloqueo=self.ruta_bloqueo)
        repetida = descripcion_modelo.operar(primera, consultar=generar, cache=cache,
                                             ruta_bloqueo=self.ruta_bloqueo)
        modificada = self.entrada(tarjeta={**primera["tarjeta"],
                                           "descripcion": "Modelo de lenguaje para programación local."})
        regenerada = descripcion_modelo.operar(modificada, consultar=generar, cache=cache,
                                               ruta_bloqueo=self.ruta_bloqueo)

        self.assertEqual(2, len(llamadas))
        self.assertEqual("en_cache", repetida["estado"])
        self.assertEqual("ok", regenerada["estado"])

    # Aceptación: defectos observados con Inkling real en la app.

    @staticmethod
    def modelo_que_razona(presupuesto_minimo, propuesta):
        """Doble de Inkling: razona ~1500 tokens antes de contestar, así que con menos presupuesto la
        respuesta sale cortada y el agente no obtiene un JSON válido (devuelve None)."""
        def consultar(_tarea, _pregunta, validar, max_tokens=1200, **_opciones):
            if max_tokens < presupuesto_minimo:
                return None
            return validar(propuesta)
        return consultar

    def test_pide_presupuesto_suficiente_para_que_el_modelo_razone_y_conteste(self):
        propuesta = {"resumen": {"texto": "Atlas es un modelo de lenguaje para código.",
                                 "evidencia": "Modelo de lenguaje de 7B parámetros para programación local."},
                     "uso": None, "puntos_fuertes": [], "limites": []}

        resultado = descripcion_modelo.operar(
            self.entrada(), consultar=self.modelo_que_razona(4096, propuesta), cache=CacheMemoria(),
            ruta_bloqueo=self.ruta_bloqueo)

        self.assertEqual("ok", resultado["estado"])
        self.assertEqual("Atlas es un modelo de lenguaje para código.", resultado["descripcion"]["resumen"])

    def test_una_afirmacion_sin_evidencia_se_descarta_pero_conserva_las_verificables(self):
        propuesta = {
            "resumen": {"texto": "Atlas es un modelo de lenguaje para código.",
                        "evidencia": "Modelo de lenguaje de 7B parámetros para programación local."},
            "uso": None,
            "puntos_fuertes": [{"texto": "Es el mejor del mundo.", "evidencia": "es el mejor del mundo"}],
            "limites": [{"texto": "Completa y explica código.",
                         "evidencia": "Completar y explicar código en español."}],
        }

        resultado = descripcion_modelo.operar(
            self.entrada(), consultar=lambda _t, _p, validar, **_o: validar(propuesta), cache=CacheMemoria(),
            ruta_bloqueo=self.ruta_bloqueo)

        descripcion = resultado["descripcion"]
        self.assertEqual("ok", resultado["estado"])
        self.assertEqual("Atlas es un modelo de lenguaje para código.", descripcion["resumen"])
        self.assertEqual([], descripcion["puntos_fuertes"])
        self.assertEqual(["Completa y explica código."], descripcion["limites"])

    def test_mas_de_cinco_limites_verificables_no_invalidan_la_respuesta(self):
        evidencia = "Completar y explicar código en español."
        propuesta = {"resumen": None, "uso": None, "puntos_fuertes": [],
                     "limites": [{"texto": f"Límite {n}.", "evidencia": evidencia} for n in range(6)]}

        resultado = descripcion_modelo.operar(
            self.entrada(), consultar=lambda _t, _p, validar, **_o: validar(propuesta), cache=CacheMemoria(),
            ruta_bloqueo=self.ruta_bloqueo)

        self.assertEqual("ok", resultado["estado"])
        self.assertEqual([f"Límite {n}." for n in range(5)], resultado["descripcion"]["limites"])

    def test_un_fallo_del_modelo_no_se_guarda_y_la_siguiente_consulta_reintenta(self):
        cache = CacheMemoria()
        fallida = descripcion_modelo.operar(
            self.entrada(), consultar=lambda *_a, **_k: None, cache=cache, ruta_bloqueo=self.ruta_bloqueo)
        self.assertEqual("sin_datos", fallida["estado"])
        self.assertEqual({}, cache.valores)
        reintento = descripcion_modelo.operar(
            self.entrada(), consultar=self.respuesta_valida, cache=cache, ruta_bloqueo=self.ruta_bloqueo)

        self.assertEqual("ok", reintento["estado"])
        self.assertEqual("Atlas es un modelo de lenguaje para código.", reintento["descripcion"]["resumen"])


if __name__ == "__main__":
    unittest.main()
