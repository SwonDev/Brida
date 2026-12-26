"""Mejora y traducción de prompts.

Sin cargar modelos, sin red externa y sin descargas reales. Todo el estado va a carpetas temporales. Lo que sí es real:
- qué modelos contestan ahora, que lo dice `carga.servido`;
- un segundo proceso que retiene el `flock` del bloqueo entre procesos;
- la firma real de `alta.dar_de_alta` (`autospec`) en el camino de producción de `planificar`;
- el `modelos-control` del mismo checkout para el despacho de extremo a extremo.
"""
import io
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import app_api, app_api_planificacion, carga, mejora_prompt, mejora_prompt_cache, mejora_prompt_modelo, memoria, rutas
from gestor_modelos.pruebas import casos_deteccion as banco
from gestor_modelos.pruebas import entorno

FIXTURE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                       "fixtures_prueba", "mejora-prompt-contrato.json")
CONTROL = entorno.binario_repositorio("modelos-control")
ORIGINAL = "Una mujer <lora:sulphur-3:0.8> con (ojos azules:1.2) en Madrid, trigger SULPHUR_STYLE"
CLAVES_CONTRATO = {"version_contrato", "operacion", "estado", "modalidad", "idioma_detectado", "texto_original",
                   "texto_resultado", "modelo", "protegidos_conservados", "cache", "accion_sugerida",
                   "plan_descarga", "error", "motivo"}


class MotorSimulado:
    """Responde con un texto fijo o con una función sobre los mensajes recibidos."""

    def __init__(self, *respuestas, ident="qwen2.5-0.5b-instruct-4bit"):
        self.ident = ident
        self.respuestas = list(respuestas)
        self.llamadas = []

    def chat(self, mensajes, *, max_tokens, temperatura):
        self.llamadas.append(mensajes)
        if not self.respuestas:
            return "sin respuesta"
        r = self.respuestas.pop(0)
        return r(mensajes) if callable(r) else r


def eco(mensajes):
    """El modelo devuelve el prompt enmascarado tal cual: la restauración debe devolver el original."""
    return mensajes[-1]["content"]


def traduccion_eco(mensajes):
    """Respuesta inglesa válida para los casos cortos de traducción con una marca protegida."""
    contenido = mensajes[-1]["content"]
    return contenido.replace("Una mujer en", "A woman in").replace("una mujer en", "a woman in")


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="mejora-prompt-")
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.cache = mejora_prompt_cache.CacheMejoras(os.path.join(self.tmp, "cache.sqlite"))
        self.bloqueo = os.path.join(self.tmp, "bloqueo.lock")
        self.estado = os.path.join(self.tmp, "prompt-modelo.json")
        self.pesos = os.path.join(self.tmp, "pesos")
        os.makedirs(self.pesos)
        for nombre, datos in (("config.json", b'{"model_type": "llama"}'), ("model.safetensors", banco.safetensors())):
            with open(os.path.join(self.pesos, nombre), "wb") as f:
                f.write(datos)
        # La guardia real necesita el catálogo y la memoria; aquí se fija el coste por tamaño de pesos.
        patch = mock.patch.object(memoria, "estimado", side_effect=lambda spec, *a, **k: {
            "base_gib": spec.get("pesos_gib"), "pico_generacion_gib": 0.5})
        patch.start()
        self.addCleanup(patch.stop)

    def catalogo(self, **modelos):
        """Entradas con pesos presentes en este Mac de prueba (la clave `ruta` apunta a una carpeta existente)."""
        return {k: {"pesos_gib": gib, "ruta": self.pesos, "vision": vision, "propio": False}
                for k, (gib, vision) in modelos.items()}


class TextoTests(Base):
    def test_lora_pesos_y_nombres_vuelven_exactos(self):
        masc, mapa = mejora_prompt.enmascarar(ORIGINAL, ["SULPHUR_STYLE"])
        self.assertIn("(ojos azules⟦", masc)  # el contenido del peso se traduce; solo «:1.2)» se fija
        self.assertEqual(mejora_prompt.restaurar(masc, mapa), ORIGINAL)

    def test_etiqueta_generica_lyco_se_conserva(self):
        texto = "bosque <lyco:estilo:0.7> al amanecer"
        masc, mapa = mejora_prompt.enmascarar(texto, [])
        self.assertNotIn("estilo", masc)
        self.assertEqual(mejora_prompt.restaurar(masc, mapa), texto)

    def test_mayuscula_inicial_y_constante_no_se_traducen(self):
        texto = "MADRID de noche con SULPHUR_STYLE"
        masc, mapa = mejora_prompt.enmascarar(texto, [])
        self.assertIn("MADRID", mapa.values())
        self.assertIn("SULPHUR_STYLE", mapa.values())
        self.assertEqual(mejora_prompt.restaurar(masc, mapa), texto)

    def test_termino_numerico_no_corrompe_los_marcadores(self):
        texto = "Una mujer <lora:a:0.8> con 10 gatos y <lora:b:0.5>"
        masc, mapa = mejora_prompt.enmascarar(texto, ["10"])
        self.assertEqual(mejora_prompt.restaurar(masc, mapa), texto)

    def test_restaurar_rechaza_marcador_repetido_o_fuera_de_orden(self):
        _, mapa = mejora_prompt.enmascarar(ORIGINAL, ["SULPHUR_STYLE"])
        self.assertIsNone(mejora_prompt.restaurar("⟦0⟧ ⟦0⟧ ⟦1⟧ ⟦2⟧ ⟦3⟧", mapa))
        self.assertIsNone(mejora_prompt.restaurar("⟦1⟧ ⟦0⟧ ⟦2⟧ ⟦3⟧", mapa))
        self.assertIsNone(mejora_prompt.restaurar("⟦0⟧ ⟦1⟧ ⟦2⟧", mapa))

    def test_limpia_razonamiento_preambulo_y_comillas(self):
        crudo = "<think>pienso</think>\nHere is the prompt: «a red fox in the snow»"
        self.assertEqual(mejora_prompt.limpiar_salida(crudo), "a red fox in the snow")

    def test_backend_usa_la_clasificacion_de_la_app_y_no_infiere_por_palabras(self):
        tabla = [
            ("barco pirata", "es"), ("castillo antiguo", "es"), ("nave espacial", "es"),
            ("flor marchita", "es"), ("ciudad futurista", "es"), ("red fox", "en"),
            ("ancient castle", "en"), ("stormy sea", "en"), ("soft warm light", "en"),
            ("barco pirata at sunset", "es"), ("red fox en el bosque", "es"),
            ("luz cálida, soft shadows", "es"), ("Ana en Madrid", "es"),
            ("Sherlock Holmes in London", "en"), ("Gaudí architecture, cielo azul", "es")
        ]
        for texto, codigo in tabla:
            with self.subTest(texto=texto):
                self.assertEqual(mejora_prompt.detectar_idioma(texto, codigo)["codigo"], codigo)
                self.assertEqual(mejora_prompt.detectar_idioma(texto)["codigo"], "und")

    def test_utilizable_distingue_prompt_de_ruido(self):
        self.assertFalse(mejora_prompt._utilizable("mejorar", "Luz:\n- dura\nN/A", "un tren de montaña"))
        self.assertTrue(mejora_prompt._utilizable("mejorar", "un tren cruza la montaña al amanecer", "un tren"))
        self.assertFalse(mejora_prompt._utilizable("traducir_ingles", "N/A", "gato rojo"))
        self.assertFalse(mejora_prompt._utilizable("traducir_ingles", "the", "gato rojo"))
        self.assertFalse(mejora_prompt._utilizable("traducir_ingles", "red", "gato rojo"))
        self.assertTrue(mejora_prompt._utilizable("traducir_ingles", "un gato rojo", "gato rojo"))
        self.assertTrue(mejora_prompt._utilizable("traducir_ingles", "a red cat", "gato rojo"))

    def test_utilizable_rechaza_bucles_de_palabras_repetidas(self):
        bucle = "red cat with soft light, red red red red red red red red red red red red"
        self.assertFalse(mejora_prompt._utilizable("mejorar", bucle, "gato rojo"))
        self.assertFalse(mejora_prompt._utilizable("traducir_ingles", bucle, "gato rojo"))

    def test_reintenta_salida_repetida_con_instruccion_de_calidad(self):
        motor = MotorSimulado("gato rojo con luz natural rojo rojo rojo rojo rojo rojo rojo rojo",
                              "gato rojo con luz natural y composición equilibrada")
        r = mejora_prompt.operar({"operacion": "mejorar", "modalidad": "imagen", "texto": "gato rojo"},
                                 motor=motor, palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual(r["estado"], "ok")
        self.assertIn("sin bucles ni repeticiones", motor.llamadas[1][0]["content"])

    def test_motor_servicio_envia_parametros_para_reducir_repeticiones(self):
        respuesta = mock.MagicMock()
        respuesta.__enter__.return_value = respuesta
        respuesta.read.return_value = json.dumps({"choices": [{"message": {"content": "a red cat"}}]}).encode()
        with mock.patch.object(mejora_prompt.claves_motor, "abrir", return_value=respuesta) as abrir:
            motor = mejora_prompt.MotorServicio("qwen3-1.7b-4bit", 1234)
            self.assertEqual(motor.chat([{"role": "user", "content": "gato rojo"}],
                                        max_tokens=50, temperatura=0.2), "a red cat")
        cuerpo = json.loads(abrir.call_args.args[0].data)
        self.assertEqual(cuerpo["frequency_penalty"], 0.5)
        self.assertEqual(cuerpo["repetition_penalty"], 1.15)

    def test_mejora_de_prompt_corto_indica_el_idioma_detectado(self):
        motor = MotorSimulado("gato rojo con luz natural")
        resultado = mejora_prompt.operar({"operacion": "mejorar", "modalidad": "imagen", "texto": "gato rojo",
                                          "idioma": "es"},
                                         motor=motor, palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual(resultado["estado"], "ok")
        sistema = motor.llamadas[0][0]["content"]
        self.assertIn("El prompt original está en español. Escribe todo el resultado en español", sistema)


class ContratoTests(Base):
    def test_rechaza_version_booleana_y_marcadores_en_el_texto(self):
        self.assertEqual(mejora_prompt.operar({"version_contrato": True, "operacion": "traducir_ingles",
                                               "texto": "hola"})["error"]["codigo"], "entrada")
        self.assertEqual(mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "a ⟦0⟧ b"})
                         ["error"]["codigo"], "entrada")

    def test_protegido_de_un_caracter_se_rechaza_como_en_el_contrato(self):
        r = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "hola", "protegidos": ["x"]})
        self.assertEqual(r["error"]["codigo"], "entrada")

    def test_mejorar_exige_modalidad(self):
        r = mejora_prompt.operar({"operacion": "mejorar", "texto": "un tren"})
        self.assertEqual(r["error"]["codigo"], "entrada")

    def test_salida_sin_marcadores_reintenta_y_no_toca_el_original(self):
        motor = MotorSimulado("sin marcadores", "tampoco", ident="qwen2.5-0.5b-instruct-4bit")
        r = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": ORIGINAL,
                                  "protegidos": ["SULPHUR_STYLE"]}, motor=motor, palabras_lora=lambda n: [])
        self.assertEqual(r["error"]["codigo"], "salida-no-valida")
        self.assertEqual(r["texto_original"], ORIGINAL)
        self.assertEqual(len(motor.llamadas), 2)

    def test_traduccion_n_a_se_rechaza_y_reintenta(self):
        motor = MotorSimulado("N/A", "N/A")
        r = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "gato rojo"}, motor=motor,
                                 palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual(r["error"]["codigo"], "salida-no-valida")
        self.assertEqual(r["texto_original"], "gato rojo")
        self.assertEqual(len(motor.llamadas), 2)

    def test_solo_pide_marcadores_cuando_el_prompt_tiene_terminos_enmascarados(self):
        sin_marcadores = MotorSimulado("a red cat")
        r1 = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "gato rojo"}, motor=sin_marcadores,
                                  palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual(r1["estado"], "ok")
        self.assertNotIn("⟦", sin_marcadores.llamadas[0][0]["content"])

        con_marcador = MotorSimulado("A woman in ⟦0⟧")
        r2 = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "Una mujer en Madrid"},
                                  motor=con_marcador, palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual(r2["estado"], "ok")
        self.assertIn(mejora_prompt._REGLA_MARCADORES, con_marcador.llamadas[0][0]["content"])

    def test_modelo_origen_se_rellena_en_texto(self):
        r = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "Una mujer en Madrid"},
                                 motor=MotorSimulado(traduccion_eco, ident="qwen2.5-0.5b-instruct-4bit"),
                                 cache=self.cache, palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual(r["modelo"]["origen"], "cargado")
        self.assertEqual(r["modelo"]["ident"], "qwen2.5-0.5b-instruct-4bit")

    def test_texto_ya_en_ingles_no_elige_ni_llama_a_nada(self):
        r = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "a red fox in the snow", "idioma": "en"},
                                 catalogo={}, vivos=[], palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual(r["estado"], "sin_cambios")

    def test_triggers_de_lora_se_protegen_aunque_el_llamador_no_los_pase(self):
        texto = "una mujer <lora:sulphur-3:0.8> con sulphur style en la playa"
        r = mejora_prompt.operar({"operacion": "mejorar", "modalidad": "imagen", "texto": texto},
                                 motor=MotorSimulado(eco), palabras_lora=lambda n: ["sulphur style"],
                                 ruta_bloqueo=self.bloqueo)
        self.assertEqual(r["estado"], "ok")
        self.assertEqual(r["texto_resultado"], texto)
        self.assertEqual(r["protegidos_conservados"], 2)  # la etiqueta y el trigger


class EleccionTests(Base):
    def elegir(self, operacion, catalogo, vivos=(), libre=50.0, ram=128.0, preferido=None):
        return mejora_prompt_modelo.elegir(operacion=operacion, catalogo=catalogo, vivos=list(vivos),
                                           libre_gib=libre, ram_gib=ram, preferido=preferido)

    def test_diagnosticar_prioriza_elegido_apto_y_filtra_traduccion(self):
        cat = self.catalogo(**{"ternary-bonsai-2.5-27b": (6.5, True), "qwen3.8-flash-next": (15, True), "hy4-flash": (5, True), "sensenova-loop-9b": (5, True),
                               "qwen3.5-0.8b": (1, True), "qwen2.5-0.5b-instruct-4bit": (0.3, False)})
        vivos = [{"ident": "qwen3.8-flash-next", "puerto": 2, "en_vuelo": 0}]
        elegido = self.elegir("diagnosticar", cat, vivos, preferido="ternary-bonsai-2.5-27b")
        sin_elegir = self.elegir("diagnosticar", cat, libre=50)
        no_apto = self.elegir("diagnosticar", cat, vivos, preferido="qwen2.5-0.5b-instruct-4bit")
        self.assertEqual([elegido["ident"], sin_elegir["ident"], no_apto["ident"]],
                         ["ternary-bonsai-2.5-27b", "qwen3.8-flash-next", "qwen3.8-flash-next"])
        ninguno = self.elegir("diagnosticar", {}, vivos=())
        self.assertEqual(ninguno["plan_descarga"]["ident"], "qwen3-1.7b-4bit")

    def test_mejorar_prefiere_el_capaz_cargado_y_ocioso(self):
        cat = self.catalogo(**{"inkling-2-mini": (18.8, True), "qwen2.5-0.5b-instruct-4bit": (0.3, False)})
        plan = self.elegir("mejorar", cat, vivos=[{"ident": "qwen2.5-0.5b-instruct-4bit", "puerto": 1, "en_vuelo": 0},
                                                  {"ident": "inkling-2-mini", "puerto": 2, "en_vuelo": 0}])
        self.assertEqual((plan["origen"], plan["ident"]), ("cargado", "inkling-2-mini"))

    def test_mejorar_nunca_elige_el_05b_aunque_sea_lo_unico_instalado(self):
        cat = self.catalogo(**{"qwen2.5-0.5b-instruct-4bit": (0.3, False)})
        plan = self.elegir("mejorar", cat)
        self.assertIsNone(plan["origen"])
        self.assertEqual(plan["plan_descarga"]["ident"], "qwen3-1.7b-4bit")

    def test_traducir_usa_el_05b_si_no_hay_otro(self):
        cat = self.catalogo(**{"qwen2.5-0.5b-instruct-4bit": (0.3, False)})
        plan = self.elegir("traducir_ingles", cat)
        self.assertEqual((plan["origen"], plan["ident"]), ("instalado", "qwen2.5-0.5b-instruct-4bit"))
        self.assertTrue(plan["requiere_carga"])

    def test_el_capaz_instalado_mas_capaz_que_quepa(self):
        cat = self.catalogo(**{"inkling-2-mini": (18.8, True), "qwen3.5-0.8b": (1.6, True)})
        plan = self.elegir("mejorar", cat, libre=5.0)  # Inkling no cabe; Qwen3.5-0.8B sí
        self.assertEqual((plan["origen"], plan["ident"]), ("instalado", "qwen3.5-0.8b"))
        self.assertEqual(plan["accion_sugerida"], {"accion": "cargar", "ident": "qwen3.5-0.8b"})

    def test_capaz_que_no_cabe_no_dispara_descarga(self):
        cat = self.catalogo(**{"inkling-2-mini": (18.8, True)})
        plan = self.elegir("mejorar", cat, libre=5.0)
        self.assertIsNone(plan["origen"])
        self.assertIsNone(plan["plan_descarga"])
        self.assertIn("no cabe", plan["motivo"])

    def test_modelo_respondiendo_da_ocupado_sin_descargar_nada(self):
        cat = self.catalogo(**{"inkling-2-mini": (18.8, True)})
        plan = self.elegir("mejorar", cat, vivos=[{"ident": "inkling-2-mini", "puerto": 2, "en_vuelo": 2}])
        self.assertTrue(plan["ocupado"])
        self.assertIsNone(plan["plan_descarga"])

    def test_plan_b2_para_mejorar_es_el_17b_y_solo_con_ram_suficiente(self):
        self.assertEqual(mejora_prompt_modelo.plan_b2(128, "mejorar")["ident"], "qwen3-1.7b-4bit")
        self.assertIsNone(mejora_prompt_modelo.plan_b2(8, "mejorar"))

    def test_el_17b_tras_el_alta_es_seleccionable(self):
        cat = self.catalogo(**{"qwen3-1.7b-4bit": (0.92, False)})
        plan = self.elegir("mejorar", cat)
        self.assertEqual((plan["origen"], plan["ident"]), ("instalado", "qwen3-1.7b-4bit"))


class VivosTests(Base):
    """Qué modelos de la lista contestan ahora: lo dice `carga.servido`, no lo que cada motor ponga en `/health`."""

    def servidos(self, **ahora):
        parche = mock.patch.object(carga, "servido", lambda ident, _spec, _instancias=None: ahora.get(
            ident.replace("-", "_").replace(".", "_"), {"cargado": False, "puerto": None, "en_vuelo": 0}))
        parche.start()
        self.addCleanup(parche.stop)
        otro = mock.patch.object(carga, "salud_instancias", dict)
        otro.start()
        self.addCleanup(otro.stop)

    def test_vivos_con_su_puerto_y_sus_peticiones(self):
        self.servidos(inkling_2_mini={"cargado": True, "puerto": 9801, "en_vuelo": 3})
        cat = {"inkling-2-mini": {"servicio": "s", "puerto": 9801}, "hy4-flash": {"servicio": "s", "puerto": 9802},
               "fuera-de-la-lista": {}}
        self.assertEqual(mejora_prompt_modelo.vivos_locales(cat), [{"ident": "inkling-2-mini", "puerto": 9801, "en_vuelo": 3}])
        self.assertFalse(mejora_prompt_modelo.esta_ocioso("inkling-2-mini", cat))
        self.assertFalse(mejora_prompt_modelo.esta_ocioso("hy4-flash", cat))   # apagado no es ocioso

    def test_cargado_y_sin_peticiones_esta_ocioso(self):
        self.servidos(inkling_2_mini={"cargado": True, "puerto": 9801, "en_vuelo": 0})
        self.assertTrue(mejora_prompt_modelo.esta_ocioso("inkling-2-mini", {"inkling-2-mini": {}}))


class CacheTests(Base):
    def test_repetir_responde_desde_cache_sin_catalogo_ni_motor(self):
        args = {"operacion": "traducir_ingles", "texto": "Una mujer en Madrid"}
        primera = mejora_prompt.operar(args, motor=MotorSimulado(traduccion_eco), cache=self.cache,
                                       palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual(primera["estado"], "ok")
        segunda = mejora_prompt.operar(args, catalogo={}, vivos=[], cache=self.cache,
                                       palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertEqual((segunda["estado"], segunda["cache"]["acierto"]), ("en_cache", True))
        self.assertEqual(segunda["texto_resultado"], primera["texto_resultado"])

    def test_otra_variante_no_reutiliza_la_cache(self):
        base = {"operacion": "traducir_ingles", "texto": "Una mujer en Madrid"}
        mejora_prompt.operar(base, motor=MotorSimulado(traduccion_eco), cache=self.cache,
                             palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        r = mejora_prompt.operar({**base, "variante": 2}, motor=MotorSimulado(traduccion_eco), cache=self.cache,
                                 palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo)
        self.assertFalse(r.get("cache", {}).get("acierto"))

    def test_la_cache_se_poda_al_limite(self):
        pequena = mejora_prompt_cache.CacheMejoras(os.path.join(self.tmp, "p.sqlite"), max_filas=3)
        for i in range(6):
            pequena.guardar(f"k{i}", {"i": i})
        self.assertEqual(pequena.total(), 3)

    def test_la_base_usa_wal_y_no_deja_conexiones_abiertas(self):
        self.cache.guardar("k", {"x": 1})
        con = sqlite3.connect(self.cache.ruta)
        try:
            self.assertEqual(con.execute("PRAGMA journal_mode").fetchone()[0], "wal")
        finally:
            con.close()
        self.assertEqual(self.cache.leer("k"), {"x": 1})

    def test_cache_rota_no_tumba_la_peticion(self):
        ruta = os.path.join(self.tmp, "rota.sqlite")
        with open(ruta, "wb") as f:
            f.write(b"esto no es sqlite" * 10)
        rota = mejora_prompt_cache.CacheMejoras(ruta)
        self.assertIsNone(rota.leer("k"))
        rota.guardar("k", {"x": 1})  # no debe lanzar
        r = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "Una mujer en Madrid"},
                                 motor=MotorSimulado(traduccion_eco), cache=rota, palabras_lora=lambda n: [],
                                 ruta_bloqueo=self.bloqueo)
        self.assertEqual(r["estado"], "ok")


class ConcurrenciaTests(Base):
    def test_preparar_modelo_respeta_el_flock_compartido(self):
        with mejora_prompt._bloqueo_proceso(self.bloqueo):
            r = mejora_prompt.operar({"operacion": "preparar_modelo", "confirmar_descarga": True},
                                     catalogo={}, vivos=[], libre_gib=50, ram_gib=128,
                                     ruta_bloqueo=self.bloqueo, ruta_estado=self.estado)
        self.assertEqual(r["error"]["codigo"], "ocupado")

    def test_otro_proceso_que_genera_da_ocupado_sin_llamar_al_motor(self):
        codigo = ("import fcntl,os,sys,time\n"
                  "fd=os.open(sys.argv[1],os.O_RDWR|os.O_CREAT,0o600)\n"
                  "fcntl.flock(fd,fcntl.LOCK_EX)\n"
                  "print('listo',flush=True)\n"
                  "time.sleep(30)\n")
        proc = subprocess.Popen([sys.executable, "-c", codigo, self.bloqueo], stdout=subprocess.PIPE, text=True)
        def cerrar():  # por PID exacto: el proceso y su tubería quedan cerrados
            proc.kill()
            proc.wait()
            proc.stdout.close()
        self.addCleanup(cerrar)
        self.assertEqual(proc.stdout.readline().strip(), "listo")
        motor = MotorSimulado(eco)
        r = mejora_prompt.operar({"operacion": "traducir_ingles", "texto": "Una mujer en Madrid"},
                                 motor=motor, cache=self.cache, palabras_lora=lambda n: [],
                                 ruta_bloqueo=self.bloqueo)
        self.assertEqual(r["error"]["codigo"], "ocupado")
        self.assertEqual(motor.llamadas, [])


class ModeloB2Tests(Base):
    # Raíz de modelos de la prueba: la deriva `almacenamiento_config.raiz_modelos_troncal`, que aquí se inyecta
    # (en el entorno aislado no hay `almacenamiento.json` y la derivación real falla cerrada).
    RAIZ_AI = "/volumen-simulado/AI"

    def preparar(self, confirmar, cache=None, raiz_ai=RAIZ_AI, **extra):
        # La caché de descarga cae en la raíz de modelos vigente por omisión; cada prueba puede fijar otra.
        with mock.patch.object(mejora_prompt_modelo, "raiz_modelos_troncal",
                               return_value=Path(raiz_ai) if raiz_ai is not None else None):
            with mock.patch.dict(os.environ, {"HF_HUB_CACHE": cache or mejora_prompt_modelo.cache_por_omision()}):
                return mejora_prompt.operar({"operacion": "preparar_modelo", "confirmar_descarga": confirmar},
                                            catalogo={}, vivos=[], libre_gib=13.0, ram_gib=128.0,
                                            ruta_estado=self.estado, ruta_bloqueo=self.bloqueo, **extra)

    def test_plan_ocupado_devuelve_ocupado_y_no_sin_modelo(self):
        plan = {"ocupado": True, "ident": None, "origen": None, "accion_sugerida": None,
                "plan_descarga": None, "motivo": "el único modelo está ocupado"}
        with mock.patch.object(mejora_prompt._modelo, "elegir", return_value=plan):
            r = self.preparar(False)
        self.assertEqual(r["estado"], "error")
        self.assertEqual(r["error"]["codigo"], "ocupado")

    def test_alta_que_lanza_no_persiste_confirmacion_y_se_puede_reintentar(self):
        snapshot = os.path.join(self.tmp, "snap")
        def descargar(_): return {"ok": True, "ruta": snapshot}
        def alta_fallida(*_): raise RuntimeError("fallo interno")
        with mock.patch.object(mejora_prompt_modelo, "_dentro_de", return_value=True):
            r = self.preparar(True, descargar=descargar, dar_alta=alta_fallida)
        self.assertEqual(r["estado"], "descargado-sin-alta")
        self.assertFalse(os.path.exists(self.estado))

    def test_sin_confirmar_no_descarga(self):
        llamadas = []
        r = self.preparar(False, descargar=lambda e: llamadas.append(e) or {"ok": True})
        self.assertEqual(r["estado"], "requiere_confirmacion")
        self.assertEqual(llamadas, [])

    def test_confirmado_descarga_y_da_de_alta_con_la_firma_real(self):
        snapshot = os.path.join(self.tmp, "snap")
        descargas = []
        def descargar(entrada):
            descargas.append(entrada)
            return {"ok": True, "ruta": snapshot}
        with mock.patch.object(mejora_prompt_modelo, "_dentro_de", return_value=True), \
                mock.patch("gestor_modelos.alta.dar_de_alta", autospec=True, return_value={
                    "estado": "ok", "ident": "qwen3-1.7b-4bit", "detalle": "dado de alta"}) as alta:
            r = self.preparar(True, descargar=descargar)
        self.assertEqual(r["estado"], "descargado")
        self.assertEqual(r["accion_sugerida"], {"accion": "cargar", "ident": "qwen3-1.7b-4bit"})
        self.assertEqual(descargas[0]["repo"], "mlx-community/Qwen3-1.7B-4bit")
        self.assertEqual(alta.call_args.args[0], "mlx-community/Qwen3-1.7B-4bit")
        self.assertEqual(alta.call_args.args[3], "mlx")
        self.assertEqual(alta.call_args.kwargs["ident"], "qwen3-1.7b-4bit")
        with open(self.estado, encoding="utf-8") as f:
            self.assertIn("confirmacion_descarga", json.load(f))

    def test_fallo_de_descarga_no_guarda_la_confirmacion(self):
        r = self.preparar(True, descargar=lambda e: {"ok": False, "error": "red caída"})
        self.assertEqual(r["error"]["codigo"], "descarga")
        siguiente = self.preparar(False, descargar=lambda e: {"ok": False, "error": "red caída"})
        self.assertEqual(siguiente["estado"], "requiere_confirmacion")

    def test_sin_disco_de_modelos_no_descarga(self):
        # Sin raíz de modelos derivable (disco no montado, otro disco en su ruta o sin configuración) falla
        # cerrado antes de descargar: el código sigue siendo `sin-nvme`.
        r = self.preparar(True, raiz_ai=None, descargar=lambda e: self.fail("no debía descargar"))
        self.assertEqual(r["error"]["codigo"], "sin-nvme")

    def test_no_descarga_fuera_de_la_biblioteca(self):
        r = self.preparar(True, cache="/tmp/fuera", descargar=lambda e: self.fail("no debía descargar"))
        self.assertEqual(r["error"]["codigo"], "destino")

    def test_cache_con_traversal_se_rechaza_antes_de_descargar(self):
        ruta = "/volumen-simulado/AI/../DATOS_ANTIGUOS/Brida/tmp/pruebas-gestor/fuera"
        r = self.preparar(True, cache=ruta, descargar=lambda e: self.fail("no debía descargar"))
        self.assertEqual(r["error"]["codigo"], "destino")

    def test_cache_con_enlace_simbolico_a_fuera_se_rechaza(self):
        raiz_ai = os.path.join(self.tmp, "NVME")
        raiz = os.path.join(raiz_ai, "huggingface", "hub")
        os.makedirs(raiz, exist_ok=True)
        enlace = os.path.join(raiz, ".prompt-escape-" + str(os.getpid()))
        os.symlink(self.tmp, enlace)
        self.addCleanup(lambda: os.path.lexists(enlace) and os.unlink(enlace))
        r = self.preparar(True, raiz_ai=raiz_ai, cache=enlace, descargar=lambda e: self.fail("no debía descargar"))
        self.assertEqual(r["error"]["codigo"], "destino")

    def test_snapshot_fuera_de_ai_o_de_cache_se_rechaza(self):
        with mock.patch("gestor_modelos.alta.dar_de_alta", autospec=True) as alta:
            r = self.preparar(True, descargar=lambda e: {"ok": True, "ruta": self.tmp})
        self.assertEqual(r["error"]["codigo"], "destino")
        alta.assert_not_called()

    def test_snapshot_con_enlace_a_fuera_de_ai_se_rechaza(self):
        raiz_ai = os.path.join(self.tmp, "NVME")
        cache = os.path.join(raiz_ai, "huggingface", "hub")
        os.makedirs(cache)
        enlace = os.path.join(cache, ".prompt-snapshot-escape-" + str(os.getpid()))
        os.symlink(self.tmp, enlace)
        self.addCleanup(lambda: os.path.lexists(enlace) and os.unlink(enlace))
        with mock.patch("gestor_modelos.alta.dar_de_alta", autospec=True) as alta:
            r = self.preparar(True, raiz_ai=raiz_ai, cache=cache, descargar=lambda e: {"ok": True, "ruta": enlace})
        self.assertEqual(r["error"]["codigo"], "destino")
        alta.assert_not_called()

    def test_la_cache_elegida_fuera_de_la_carpeta_de_modelos_se_acepta(self):
        cache = os.path.join(self.tmp, "cache-propia", "hub")
        snapshot = os.path.join(cache, "models--x", "snapshots", "r")
        os.makedirs(snapshot)
        with mock.patch.object(mejora_prompt_modelo.rutas, "HF_HUB", cache), \
                mock.patch("gestor_modelos.alta.dar_de_alta", autospec=True,
                           return_value={"estado": "ok", "ident": "x", "detalle": "alta"}):
            r = self.preparar(True, cache=cache, descargar=lambda e: {"ok": True, "ruta": snapshot})
        self.assertEqual(r["estado"], "descargado", r)

    def test_la_raiz_ai_no_se_acepta_como_cache_estricta(self):
        r = self.preparar(True, cache=self.RAIZ_AI, descargar=lambda e: self.fail("no debía descargar"))
        self.assertEqual(r["error"]["codigo"], "destino")

    def test_patrones_b2_incluyen_modelos_en_fragmentos(self):
        self.assertIn("model-*.safetensors", mejora_prompt_modelo.PATRONES_B2)

    def test_descarga_b2_usa_api_real_hf_y_emite_progreso(self):
        eventos = []
        plan = mejora_prompt_modelo.plan_b2(128, "mejorar")
        cache = self.RAIZ_AI + "/huggingface/hub"
        with mock.patch.object(mejora_prompt_modelo, "raiz_modelos_troncal", return_value=Path(self.RAIZ_AI)), \
                mock.patch.dict(os.environ, {"HF_HUB_CACHE": cache}), \
                mock.patch.object(mejora_prompt_modelo, "_dentro_de", return_value=True), \
                mock.patch("gestor_modelos.hf.descargar", return_value=os.path.join(self.tmp, "snap")) as hf, \
                mock.patch("gestor_modelos.alta.dar_de_alta", autospec=True, return_value={
                    "estado": "ok", "ident": plan["ident"], "detalle": "alta"}):
            resultado = mejora_prompt_modelo.descargar_b2(
                plan, confirmado=True, ruta_estado=self.estado, al_progreso=lambda *a, **k: eventos.append((a, k)))
        self.assertEqual(resultado["estado"], "descargado")
        hf.assert_called_once()
        args, kwargs = hf.call_args
        self.assertEqual(args[:2], (plan["repo"], plan["revision"]))
        self.assertIn("model-*.safetensors", args[2])
        self.assertEqual(kwargs["cache_dir"], cache)
        self.assertTrue(any(evento[0][0] == "descargando" for evento in eventos))


class FixtureTests(Base):
    def test_el_fixture_se_ejecuta_por_operar(self):
        with open(FIXTURE, encoding="utf-8") as f:
            fixture = json.load(f)
        self.assertEqual(fixture["version_contrato"], 1)
        for caso in fixture["casos"]:
            with self.subTest(caso=caso["nombre"]):
                motor = MotorSimulado(caso["respuesta_motor"], ident=caso["motor_ident"]) \
                    if caso.get("respuesta_motor") else None
                catalogo = json.loads(json.dumps(caso.get("catalogo", {})).replace("@TMP", self.pesos))
                r = mejora_prompt.operar(caso["entrada"], motor=motor, catalogo=catalogo,
                                         vivos=caso.get("vivos", []), libre_gib=caso.get("libre_gib", 50.0),
                                         ram_gib=caso.get("ram_gib", 128.0), cache=self.cache,
                                         palabras_lora=lambda n: [], ruta_bloqueo=self.bloqueo,
                                         ruta_estado=self.estado)
                self.assertTrue(set(r) <= CLAVES_CONTRATO, set(r) - CLAVES_CONTRATO)
                for clave, esperado in caso["esperado"].items():
                    self.assertEqual(r.get(clave), esperado, clave)


class DespachoTests(Base):
    def test_app_api_solo_admite_la_forma_json_stdin(self):
        r = app_api.despachar(["mejora-prompt", "--json-stdin", "extra"], stdin=io.StringIO("{}"))
        self.assertEqual(r.get("estado"), "error")

    def test_json_prompt_malformado_y_exceso_tienen_error_entrada_y_limite_correcto(self):
        invalido = app_api.despachar(["mejora-prompt", "--json-stdin"], stdin=io.StringIO("{"))
        self.assertEqual(invalido["error"]["codigo"], "entrada")
        grande = app_api.despachar(["mejora-prompt", "--json-stdin"], stdin=io.StringIO(" " * (64 * 1024 + 1)))
        self.assertEqual(grande["error"]["codigo"], "entrada")
        self.assertIn("65536 bytes", grande["error"]["mensaje"])

    def test_app_api_emite_progreso_tipado_por_stderr(self):
        salida = io.StringIO()
        entrada = io.StringIO(json.dumps({"version_contrato": 1, "operacion": "preparar_modelo"}))
        with mock.patch.object(app_api_planificacion, "_leer_json_limitado", return_value={"operacion": "preparar_modelo"}), \
                mock.patch("gestor_modelos.mejora_prompt.operar", side_effect=lambda e, **kw: (
                    kw["al_progreso"]("descargando", bytes=12, total=34) or {"estado": "ok"})), \
                mock.patch("sys.stderr", salida):
            resultado = app_api.despachar(["mejora-prompt", "--json-stdin"], stdin=entrada)
        self.assertEqual(resultado["estado"], "ok")
        self.assertIn('BRIDA_PROGRESS:{"fase":"descargando","bytes":12,"total":34}', salida.getvalue())

    def test_modelos_control_despacha_de_extremo_a_extremo(self):
        if not os.path.exists(CONTROL):
            self.skipTest("no existe modelos-control en la ruta indicada")
        # Overlay temporal completo: módulos de plataforma reales y los módulos bajo prueba.
        lib = os.path.join(self.tmp, "lib")
        paquete = os.path.join(lib, "gestor_modelos")
        os.makedirs(paquete)
        produccion = os.path.dirname(os.path.abspath(rutas.__file__))
        propios = {n for n in os.listdir(produccion) if n.startswith("app_api") and n.endswith(".py")}
        propios |= {"mejora_prompt.py", "mejora_prompt_modelo.py", "mejora_prompt_cache.py"}
        for nombre in os.listdir(produccion):
            if nombre in propios:
                continue
            os.symlink(os.path.join(produccion, nombre), os.path.join(paquete, nombre), target_is_directory=True)
        borrador = os.path.dirname(os.path.abspath(mejora_prompt.__file__))
        for nombre in propios:
            shutil.copy2(os.path.join(borrador, nombre), os.path.join(paquete, nombre))
        entorno = {**os.environ, "GESTOR_LIB": lib}
        entrada = json.dumps({"version_contrato": 1, "operacion": "traducir_ingles", "idioma": "en",
                              "texto": "a red fox in the snow"})
        proc = subprocess.run([sys.executable, CONTROL, "mejora-prompt", "--json-stdin"], input=entrada,
                              capture_output=True, text=True, timeout=120, env=entorno)
        self.assertEqual(proc.returncode, 0, proc.stderr[-400:])
        datos = json.loads(proc.stdout)
        self.assertEqual((datos["operacion"], datos["estado"]), ("traducir_ingles", "sin_cambios"))


if __name__ == "__main__":
    unittest.main()
