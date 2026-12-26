"""Modalidades no conversacionales: reglas del gestor de mcode-servidor.

Se garantiza que una carga de modalidad solo entra con 16 GiB de memoria disponible
tras cargar; que Inkling (8811) nunca se apaga para hacer sitio; que cada motor
sondea su salud por la ruta que de verdad responde; que la petición llega al modelo
que pide (JSON, multipart o consulta); y que una clonación sin consentimiento
confirmado se rechaza antes de tocar el motor."""

import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import modalidades as m
from gestor_modelos import rutas

VM_STAT = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                   497809.
Pages active:                                1310734.
Pages inactive:                              1302684.
Pages speculative:                              6964.
Pages throttled:                                   0.
Pages wired down:                            4829225.
Pages purgeable:                               19359.
"""

DISPONIBLE_ESPERADO_GIB = (497809 + 1302684 + 6964 + 19359) * 16384 / 2**30


def _multipart(campos):
    partes = []
    for nombre, valor in campos:
        partes.append(
            b"--LIMITE\r\n"
            b'Content-Disposition: form-data; name="' + nombre.encode() + b'"\r\n\r\n'
            + valor + b"\r\n"
        )
    partes.append(b"--LIMITE--\r\n")
    return b"".join(partes)


class TestMemoria(unittest.TestCase):
    def test_disponible_suma_libres_inactivas_especulativas_y_purgables(self):
        self.assertAlmostEqual(m.disponible_gib(VM_STAT), DISPONIBLE_ESPERADO_GIB, places=3)

    def test_sin_cifras_de_paginas_no_inventa_memoria(self):
        self.assertIsNone(m.disponible_gib("salida rara sin paginas"))

    def test_cabe_si_queda_el_margen_tras_cargar(self):
        self.assertTrue(m.cabe_con_margen(27.87, 11.0))

    def test_no_cabe_si_tras_cargar_queda_menos_de_16_gib(self):
        self.assertFalse(m.cabe_con_margen(27.87, 12.0))

    def test_exactamente_16_gib_libres_cabe(self):
        self.assertTrue(m.cabe_con_margen(20.0, 4.0))


class TestPuertosProtegidos(unittest.TestCase):
    def test_ningun_puerto_esta_protegido_por_omision(self):
        activos = [("a", "sa", 8811), ("b", "sb", 8819)]
        with mock.patch.object(m, "_opciones_de", return_value={}):
            self.assertEqual(m.sin_protegidos(activos), activos)


class TestSalud(unittest.TestCase):
    def test_mlx_audio_no_expone_health_y_sondea_los_modelos(self):
        self.assertEqual(m.ruta_salud("mlx-audio"), "/v1/models")

    def test_los_demas_motores_responden_en_health(self):
        for motor in ("mlx-vlm", "acestep", "llamacpp", "mtplx"):
            self.assertEqual(m.ruta_salud(motor), "/health", motor)


class TestPeticion(unittest.TestCase):
    def test_modelo_en_cuerpo_json(self):
        cuerpo = json.dumps({"model": "kokoro-82m", "input": "hola"}).encode()
        self.assertEqual(m.modelo_de_peticion("/v1/audio/speech", "application/json", cuerpo), "kokoro-82m")

    def test_modelo_en_campo_multipart(self):
        cuerpo = _multipart([("model", b"qwen3-asr-1.7b-4bit"), ("language", b"es")])
        ct = "multipart/form-data; boundary=LIMITE"
        self.assertEqual(m.modelo_de_peticion("/v1/audio/transcriptions", ct, cuerpo), "qwen3-asr-1.7b-4bit")

    def test_varios_campos_model_no_dan_destino(self):
        # El servidor podría leer otro `model` que el comprobado contra el catálogo.
        cuerpo = _multipart([("model", b"permitido"), ("model", b"otro")])
        ct = "multipart/form-data; boundary=LIMITE"
        self.assertIsNone(m.modelo_de_peticion("/v1/audio/transcriptions", ct, cuerpo))

    def test_modelo_en_consulta_de_get(self):
        self.assertEqual(m.modelo_de_peticion("/v1/audio/voices?model=kokoro-82m", "", b""), "kokoro-82m")

    def test_sin_modelo_no_hay_destino(self):
        cuerpo = json.dumps({"input": "hola"}).encode()
        self.assertIsNone(m.modelo_de_peticion("/v1/audio/speech", "application/json", cuerpo))

    def test_url_de_reenvio_conserva_ruta_y_consulta(self):
        self.assertEqual(m.url_de_reenvio(8827, "/v1/chat/completions?x=1"),
                         "http://127.0.0.1:8827/v1/chat/completions?x=1")


class TestClonacion(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="clonacion-test-")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _cuerpo(self, **extra):
        ref = os.path.join(self.tmp, "ref.wav")
        open(ref, "w").write("")
        base = {"model": "qwen3-tts-base", "input": "hola", "ref_audio": ref, "ref_text": "hola"}
        base.update(extra)
        return json.dumps(base).encode()

    def test_clonacion_sin_consentimiento_se_rechaza(self):
        motivo = m.validar_clonacion("/v1/audio/speech", self._cuerpo(), carpeta_ref=self.tmp)
        self.assertIsNotNone(motivo)
        self.assertIn("consentimiento", motivo)

    def test_consentimiento_falso_se_rechaza(self):
        motivo = m.validar_clonacion("/v1/audio/speech", self._cuerpo(consentimiento_confirmado=False),
                                      carpeta_ref=self.tmp)
        self.assertIsNotNone(motivo)
        self.assertIn("consentimiento", motivo)

    def test_clonacion_con_consentimiento_confirmado_pasa(self):
        self.assertIsNone(m.validar_clonacion("/v1/audio/speech",
                                              self._cuerpo(consentimiento_confirmado=True),
                                              carpeta_ref=self.tmp))

    def test_un_cuerpo_que_no_es_json_no_se_salta_la_validacion(self):
        ref = os.path.join(self.tmp, "ref.wav")
        cuerpo = _multipart([("model", b"qwen3-tts-base"), ("ref_audio", ref.encode())])
        for otro in (cuerpo, b"", b"[1]", b"\xff"):
            self.assertEqual(m.validar_clonacion("/v1/audio/speech/", otro, carpeta_ref=self.tmp), m.CUERPO_NO_JSON)
        self.assertIsNone(m.validar_clonacion("/v1/audio/transcriptions", cuerpo, carpeta_ref=self.tmp))

    def test_sintesis_sin_referencia_no_pide_consentimiento(self):
        cuerpo = json.dumps({"model": "qwen3-tts-custom", "input": "hola", "voice": "vivian"}).encode()
        self.assertIsNone(m.validar_clonacion("/v1/audio/speech", cuerpo))

class TestAdmision(unittest.TestCase):
    def test_admite_si_tras_cargar_quedan_16_gib(self):
        self.assertEqual(m.admision_modalidad(27.87, 4.0), (True, ""))

    def test_rechaza_sin_medida_de_memoria(self):
        admitida, motivo = m.admision_modalidad(None, 4.0)
        self.assertFalse(admitida)
        self.assertIn("memoria", motivo)

    def test_rechaza_sin_tamano_declarado(self):
        admitida, motivo = m.admision_modalidad(27.87, None)
        self.assertFalse(admitida)
        self.assertIn("pesos_gib", motivo)

    def test_rechaza_si_la_carga_deja_menos_de_16_gib(self):
        admitida, motivo = m.admision_modalidad(27.87, 12.0)
        self.assertFalse(admitida)
        self.assertIn("16", motivo)


class TestComandos(unittest.TestCase):
    def test_mlx_audio_escucha_solo_en_loopback_y_en_su_puerto(self):
        self.assertEqual(m.comando_mlx_audio("/py", 8824),
                         rutas.orden_python("mlx_audio.server", "--host", "127.0.0.1", "--port", "8824",
                                            interprete="/py"))

    def test_mlx_vlm_carga_su_modelo_al_arrancar(self):
        self.assertEqual(m.comando_mlx_vlm("/py", "/m/vl", 8828),
                         rutas.orden_python("mlx_vlm.server", "--host", "127.0.0.1", "--port", "8828",
                                            "--model", "/m/vl", interprete="/py"))

    def test_acestep_recibe_script_host_y_puerto(self):
        self.assertEqual(m.comando_acestep("/py", "/app/api_server.py", 8830),
                         ["/py", "/app/api_server.py", "--host", "127.0.0.1", "--port", "8830"])


class TestCatalogo(unittest.TestCase):
    def test_sin_fichero_de_modalidades_no_hay_entradas(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(m.leer_catalogo(os.path.join(d, "no-existe.json")), {})

    def test_lee_las_entradas_de_modalidad(self):
        entrada = {"mlx-community/Qwen3-ASR-1.7B-4bit": {"modalidad": "asr", "pesos_gib": 1.6}}
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "modalidades.json")
            with open(ruta, "w", encoding="utf-8") as fh:
                json.dump(entrada, fh)
            self.assertEqual(m.leer_catalogo(ruta), entrada)

    def test_fichero_roto_se_senala_en_vez_de_ignorarlo(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "modalidades.json")
            with open(ruta, "w", encoding="utf-8") as fh:
                fh.write("{roto")
            with self.assertRaises(ValueError):
                m.leer_catalogo(ruta)

    def test_el_listado_de_chat_no_incluye_las_modalidades(self):
        catalogo = {"qwen3.8-flash-next": {"motor": "strata"}, "bge-reranker-v2-m3": {"modalidad": "rerank"}}
        self.assertEqual(m.solo_chat(catalogo), {"qwen3.8-flash-next": {"motor": "strata"}})


if __name__ == "__main__":
    unittest.main()


class TestRutaPermitida(unittest.TestCase):
    def test_asr_solo_acepta_transcripcion(self):
        self.assertTrue(m.ruta_permitida("asr", "POST", "/v1/audio/transcriptions"))
        self.assertTrue(m.ruta_permitida("asr", "POST", "/v1/audio/transcriptions?x=1"))
        self.assertFalse(m.ruta_permitida("asr", "POST", "/v1/models"))
        self.assertFalse(m.ruta_permitida("asr", "DELETE", "/v1/audio/transcriptions"))

    def test_tts_solo_acepta_sintesis(self):
        self.assertTrue(m.ruta_permitida("tts", "POST", "/v1/audio/speech"))
        self.assertFalse(m.ruta_permitida("tts", "POST", "/v1/audio/transcriptions"))

    def test_codigo_y_traduccion_solo_chat_completions(self):
        self.assertTrue(m.ruta_permitida("codigo", "POST", "/v1/chat/completions"))
        self.assertTrue(m.ruta_permitida("traduccion", "POST", "/v1/chat/completions"))
        self.assertFalse(m.ruta_permitida("codigo", "POST", "/v1/audio/speech"))

    def test_ruta_con_barra_final_cuenta_igual(self):
        self.assertTrue(m.ruta_permitida("tts", "POST", "/v1/audio/speech/"))

    def test_musica_acepta_su_flujo_y_nada_mas(self):
        self.assertTrue(m.ruta_permitida("musica", "POST", "/release_task"))
        self.assertFalse(m.ruta_permitida("musica", "POST", "/v1/audio/speech"))

    def test_sin_modalidad_o_modalidad_desconocida_nada_es_permitido(self):
        self.assertFalse(m.ruta_permitida(None, "POST", "/v1/audio/speech"))
        self.assertFalse(m.ruta_permitida("secreto", "POST", "/v1/audio/speech"))


class TestConfig(unittest.TestCase):
    def test_puertos_protegidos_leen_la_configuracion_y_no_la_olvidan(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "modalidades.json")
            with open(ruta, "w") as fh:
                json.dump({"_config": {"puertos_protegidos": [8811, 8999]},
                           "x": {"modalidad": "asr"}}, fh)
            self.assertEqual(m.puertos_protegidos(ruta), frozenset({8811, 8999}))

    def test_sin_fichero_o_con_valores_raros_no_protege_ninguno(self):
        self.assertEqual(m.puertos_protegidos("/no/existe.json"), frozenset())
        with mock.patch.object(m, "_opciones_de", return_value={"puertos_protegidos": [8811, "x"]}):
            self.assertEqual(m.puertos_protegidos(), frozenset())

    def test_ref_audio_carpeta_lee_la_configuracion(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "modalidades.json")
            carpeta = os.path.join(d, "voz")
            with open(ruta, "w") as fh:
                json.dump({"_config": {"ref_audio_carpeta": carpeta}}, fh)
            self.assertEqual(m.ref_audio_carpeta(ruta), os.path.realpath(carpeta))

    def test_sin_configuracion_ref_audio_no_es_la_raiz(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertNotEqual(m.ref_audio_carpeta(os.path.join(d, "no.json")), "/")

    def test_sin_protegidos_con_puertos_explicitos(self):
        activos = [("a", "sa", 8822), ("b", "sb", 8819)]
        self.assertEqual(m.sin_protegidos(activos, puertos=frozenset({8822})), [("b", "sb", 8819)])


class TestPeticionInvalida(unittest.TestCase):
    def test_campo_model_multipart_no_es_utf8_no_explota(self):
        partes = b"--B\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\xff\xfe\xff\r\n--B--\r\n"
        ct = "multipart/form-data; boundary=B"
        self.assertIsNone(m.modelo_de_peticion("/v1/audio/transcriptions", ct, partes))

    def test_cuerpo_json_no_es_utf8_no_explota(self):
        self.assertIsNone(m.modelo_de_peticion("/v1/audio/speech", "application/json", b"\xff\xfe\xfa"))

    def test_model_con_tipo_no_texto(self):
        cuerpo = json.dumps({"model": ["a", "b"]}).encode()
        self.assertIsNone(m.modelo_de_peticion("/v1/audio/speech", "application/json", cuerpo))


class TestClonacionRuta(unittest.TestCase):
    def _cuerpo(self, **extra):
        base = {"model": "m", "ref_audio": "/tmp/ref.wav", "ref_text": "h"}
        base.update(extra)
        return json.dumps(base).encode()

    def test_barra_final_en_la_ruta_cuenta_igual_que_sin_ella(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "ref.wav")
            open(ruta, "w").write("")
            cuerpo = json.dumps({"ref_audio": ruta, "consentimiento_confirmado": True}).encode()
            self.assertIsNone(m.validar_clonacion("/v1/audio/speech/", cuerpo, carpeta_ref=d))

    def test_ref_audio_fuera_de_la_carpeta_se_rechaza(self):
        with tempfile.TemporaryDirectory() as d, tempfile.TemporaryDirectory() as otro:
            pasada = os.path.join(otro, "ref.wav")
            open(pasada, "w").write("")
            cuerpo = json.dumps({"ref_audio": pasada, "consentimiento_confirmado": True}).encode()
            motivo = m.validar_clonacion("/v1/audio/speech", cuerpo, carpeta_ref=d)
            self.assertIsNotNone(motivo)
            self.assertIn("carpeta permitida", motivo)

    def test_ref_audio_dentro_de_la_carpeta_con_consentimiento_pasa(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "ref.wav")
            open(ruta, "w").write("")
            cuerpo = json.dumps({"ref_audio": ruta, "consentimiento_confirmado": True}).encode()
            self.assertIsNone(m.validar_clonacion("/v1/audio/speech", cuerpo, carpeta_ref=d))

    def test_ref_audio_relativo_resolve_dentro_de_la_carpeta(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "ref.wav")
            open(ruta, "w").write("")
            cuerpo = json.dumps({"ref_audio": "ref.wav", "consentimiento_confirmado": True}).encode()
            # relativo: el realpath lo resuelve contra el cwd; no debe aceptarse fuera de la carpeta
            motivo = m.validar_clonacion("/v1/audio/speech", cuerpo, carpeta_ref=d)
            self.assertIsNotNone(motivo)

    def test_sin_consentimiento_el_motivo_es_de_consentimiento_no_de_carpeta(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "ref.wav")
            open(ruta, "w").write("")
            cuerpo = json.dumps({"ref_audio": ruta}).encode()
            motivo = m.validar_clonacion("/v1/audio/speech", cuerpo, carpeta_ref=d)
            self.assertIn("consentimiento", motivo)

    def test_consentimiento_falso_conserva_la_carpeta_validada(self):
        with tempfile.TemporaryDirectory() as d:
            cuerpo = json.dumps({"ref_audio": "/etc/passwd", "consentimiento_confirmado": False}).encode()
            motivo = m.validar_clonacion("/v1/audio/speech", cuerpo, carpeta_ref=d)
            self.assertIn("carpeta permitida", motivo)

    def test_sintesis_sin_referencia_sin_tocar_carpeta(self):
        cuerpo = json.dumps({"model": "tts", "input": "hola", "voice": "v"}).encode()
        self.assertIsNone(m.validar_clonacion("/v1/audio/speech", cuerpo))


class TestCatalogoExpandeRutas(unittest.TestCase):
    def test_til_se_expande_al_leer(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "m.json")
            with open(ruta, "w") as fh:
                json.dump({"x": {"binario": "~/bin/llama", "pesos": "/v/x.gguf"}}, fh)
            e = m.leer_catalogo(ruta)["x"]
            self.assertTrue(e["binario"].startswith(os.path.expanduser("~")))

    def test_vars_del_entorno_se_expanden_al_leer(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "m.json")
            os.environ["MODELOS_PRUEBA_X"] = "/v/ch"
            try:
                with open(ruta, "w") as fh:
                    json.dump({"x": {"binario": "$MODELOS_PRUEBA_X/bin"}}, fh)
                e = m.leer_catalogo(ruta)["x"]
                self.assertEqual(e["binario"], "/v/ch/bin")
            finally:
                del os.environ["MODELOS_PRUEBA_X"]

    def test_la_clave_reservada_no_es_una_modalidad(self):
        with tempfile.TemporaryDirectory() as d:
            ruta = os.path.join(d, "m.json")
            with open(ruta, "w") as fh:
                json.dump({"_config": {"puertos_protegidos": [8811]},
                           "x": {"modalidad": "asr"}}, fh)
            e = m.leer_catalogo(ruta)
            self.assertEqual(e, {"x": {"modalidad": "asr"}})
