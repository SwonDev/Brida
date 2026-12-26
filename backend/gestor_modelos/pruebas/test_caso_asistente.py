"""Contrato de caso y evidencia: ida y vuelta, errores tipados, privacidad, IDs y límites.

Pruebas de comportamiento: cada error tipado con su código, cada clase de dato privado en cada campo
de texto, los límites en su frontera y los adaptadores con las respuestas reales que consumen.
Los secretos y rutas son sintéticos.
"""
# portabilidad: fixture sintético
# Motivo: las claves y tokens de esta prueba son entradas ficticias para verificar validación y redacción.
from __future__ import annotations

import json
import os
import shutil
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import caso_asistente as ca  # noqa: E402
from gestor_modelos import rutas, util  # noqa: E402

# Una muestra por clase de dato que no puede quedar en el caso: (texto, fragmentos que delatan la fuga).
PRIVADOS = {
    "ruta personal": ("falta /Users/alguien/.config/ajustes.json", ("alguien", "/Users")),
    "ruta de volumen": ("falta /Volumes/DiscoDePrueba/AI/pesos.bin", ("DiscoDePrueba",)),
    "secreto de HF": ("rechazado hf_sinteticoNoReal1234567890", ("sinteticoNoReal",)),
    "cabecera Bearer": ("enviado Bearer abcd1234efgh5678 sin permiso", ("abcd1234",)),
    "asignación": ("password: claveSintetica99 rechazada", ("claveSintetica99",)),
    "IP": ("sin respuesta de 192.168.1.10:8080", ("192.168.1.10",)),
    "host local": ("sin respuesta de EquipoDePrueba.local", ("EquipoDePrueba",)),
    "token partido": ("rechazado hf_sintetico\nNoReal1234567890", ("NoReal1234567890",)),
    "token con nulo": ("rechazado hf_sintetico\x00NoReal1234567890", ("NoReal1234567890",)),
}
# Lo que ningún identificador (modelo, referencia, proveedor) admite.
NO_IDENTIFICADORES = (
    "/Users/alguien/modelos/qwen.gguf", "~/modelos/qwen", "Users/alguien", "C:/Users/alguien",
    "..\\qwen", "modelos/locales/qwen.gguf", "https://servidor/qwen", "alguien@equipo",
    "hf_sinteticoNoReal1234567890", "sk-sintetico1234567890", "192.168.1.10:8080", "fe80::1",
    "2001:db8:0:0:0:0:0:1", "EquipoDePrueba.local", "nas.lan:8080", "qwen\x00", "qw\nen", "qwen\x1b[31m",
    "qwen\u200b", "\u202eqwen", "qwen\ud800", "１９２.168.1.10", "(EquipoDePrueba.local)", "nas.lan,",
    "dir /etc", "(/etc", "etc/passwd", "%2FUsers%2Falguien",
)


def _caso_completo() -> dict:
    adjunto = ca.nuevo_adjunto("log", "motor-caido.log", 2048)
    evidencia = ca.nueva_evidencia("adjunto", adjunto["id"], "el motor no respondió a la sonda")
    hallazgo = ca.nuevo_hallazgo("motor_caido", "el servicio del modelo salió con error", [evidencia["id"]])
    caso = ca.nuevo_caso("diagnostico", "qwen4-35b-a3b")
    caso["adjuntos"] = [adjunto]
    caso["evidencias"] = [evidencia]
    caso["hallazgos"] = [hallazgo]
    return caso


def _evidencia(**cambios) -> dict:
    base = {"id": ca.nuevo_id("evidencia"), "fuente": "logs", "referencia": "motor:mlx",
            "resumen": "sin respuesta", "capturado": "2026-12-07T19:00:00Z"}
    return dict(base, **cambios)


class _Base(unittest.TestCase):
    def assertCodigo(self, codigo: str, fn, *args, **kwargs):
        with self.assertRaises(ca.ErrorCaso) as ctx:
            fn(*args, **kwargs)
        self.assertEqual(ctx.exception.codigo, codigo, ctx.exception.mensaje)
        return ctx.exception


class TestIdaYVuelta(_Base):
    def test_serializar_parsear_recupera_el_caso_exacto(self):
        caso = _caso_completo()
        texto = ca.serializar(caso)
        self.assertEqual(ca.parsear_caso(texto), caso)
        self.assertEqual(texto, json.dumps(caso, sort_keys=True, ensure_ascii=False, separators=(",", ":")))

    def test_serializar_emite_lo_normalizado(self):
        sucio = dict(_caso_completo(), modelo="  qwen4  ")
        sucio["evidencias"] = [dict(sucio["evidencias"][0], resumen="  sin\nrespuesta  ")]
        texto = ca.serializar(sucio)
        leido = ca.parsear_caso(texto)
        self.assertEqual((leido["modelo"], leido["evidencias"][0]["resumen"]), ("qwen4", "sin respuesta"))
        self.assertEqual(leido, ca.validar_caso(sucio))
        self.assertEqual(ca.serializar(leido), texto)

    def test_conserva_todos_los_campos_tambien_los_opcionales(self):
        capacidad = ca.nueva_capacidad("mlx-community/Qwen3.5-35B-A3B-4bit", ["texto", "tools"], 131072,
                                       True, proveedor="mlx-serve")
        caso = dict(_caso_completo(), capacidad=capacidad, actualizado="2026-12-08T10:00:00+01:00",
                    plan_id="plan_ab12-CD")
        leido = ca.parsear_caso(ca.serializar(caso))
        self.assertEqual(leido, caso)
        self.assertEqual(leido["capacidad"]["proveedor"], "mlx-serve")

    def test_opcionales_ausentes_se_normalizan_a_nulo(self):
        caso = _caso_completo()
        for clave in ca.OPCIONALES_CASO:
            del caso[clave]
        leido = ca.validar_caso(caso)
        self.assertEqual([leido[clave] for clave in ca.OPCIONALES_CASO], [None, None, None])

    def test_texto_corriente_se_conserva_literal(self):
        for resumen in ("El volumen «Brida» no responde… N.º 1, con ñ",
                        "El motor no respondió a la sonda. Revisa el registro. Fin."):
            self.assertEqual(ca.validar_evidencia(_evidencia(resumen=resumen))["resumen"], resumen)
            caso = _caso_completo()
            caso["evidencias"][0]["resumen"] = resumen
            texto = ca.serializar(caso)
            self.assertNotIn("\\u", texto)
            self.assertEqual(ca.parsear_caso(texto)["evidencias"][0]["resumen"], resumen)

    def test_los_seis_estados_del_caso_recuperan(self):
        for estado in ca.ESTADOS_CASO:
            caso = ca.nuevo_caso("diagnostico", "qwen4-35b-a3b", estado=estado)
            self.assertEqual(ca.parsear_caso(ca.serializar(caso))["estado"], estado)


class TestVersion(_Base):
    def _v2(self) -> dict:
        """Un caso v2 verosímil: campo nuevo, campo retirado, tipo cambiado y evidencia ampliada."""
        v2 = dict(_caso_completo(), version_contrato=2, sintoma={"texto": "no arranca"},
                  estado={"fase": "abierto", "paso": 1})
        del v2["origen"]
        v2["evidencias"] = [dict(v2["evidencias"][0], confianza=0.8)]
        return v2

    def test_un_v2_real_es_version_futura(self):
        self.assertCodigo("version_futura", ca.validar_caso, self._v2())
        self.assertCodigo("version_futura", ca.parsear_caso, json.dumps(self._v2()))
        self.assertCodigo("version_futura", ca.validar_caso, {"version_contrato": 2})
        self.assertCodigo("version_futura", ca.serializar, self._v2())

    def test_version_no_entera_o_antigua(self):
        for version in ("1", 1.0, True, 0, None):
            self.assertCodigo("valor_invalido", ca.validar_caso,
                              dict(_caso_completo(), version_contrato=version))


class TestErroresTipados(_Base):
    def test_clave_extra_en_caso_y_en_adjunto(self):
        caso = dict(_caso_completo(), nota_interna="x")
        self.assertCodigo("clave_extra", ca.validar_caso, caso)
        adjunto = dict(caso["adjuntos"][0], ruta="/Users/alguien/log.txt")
        self.assertCodigo("clave_extra", ca.validar_adjunto, adjunto)

    def test_campo_obligatorio_ausente(self):
        caso = _caso_completo()
        del caso["estado"]
        self.assertCodigo("campo_faltante", ca.validar_caso, caso)
        adjunto = {k: v for k, v in caso["adjuntos"][0].items() if k != "nombre"}
        self.assertCodigo("campo_faltante", ca.validar_adjunto, adjunto)

    def test_valor_fuera_de_lista_o_de_tipo_hostil(self):
        self.assertCodigo("valor_invalido", ca.validar_caso, dict(_caso_completo(), estado="borrador"))
        for codigo in ("causa_inventada", ["motor_caido"], {"a": 1}):
            self.assertCodigo("valor_invalido", ca.nuevo_hallazgo, codigo, "x", [])
        self.assertCodigo("clave_extra", ca.validar_caso, {**_caso_completo(), 7: "x"})
        self.assertCodigo("valor_invalido", ca.validar_caso, dict(_caso_completo(), plan_id="a b/c"))

    def test_instante_exige_hora_y_zona(self):
        for malo in ("2026-12-07", "2026-12-07T19:00:00", "2026-12-07\x0019:00:00Z", "2026-13-07T19:00:00Z"):
            self.assertCodigo("valor_invalido", ca.validar_evidencia, _evidencia(capturado=malo))

    def test_evidencia_citada_ausente(self):
        caso = _caso_completo()
        caso["hallazgos"][0]["evidencias"] = [ca.nuevo_id("evidencia")]
        self.assertCodigo("evidencia_inexistente", ca.validar_caso, caso)


class TestIds(_Base):
    def test_id_de_evidencia_con_ruta_rechazado(self):
        caso = _caso_completo()
        for malo in ("/Users/alguien/Desktop/log.txt", "ev_/Volumes/DatosPrueba/AI/modelos",
                     "ev_550e8400-e29b-41d4-a716-446655440000", "ev_", "EV_0123456789ABCDEF"):
            caso["evidencias"][0]["id"] = malo
            error = self.assertCodigo("id_invalido", ca.validar_caso, caso)
            self.assertNotIn("alguien", error.mensaje)

    def test_cada_tipo_exige_su_prefijo(self):
        caso = _caso_completo()
        ajeno = ca.nuevo_id("evidencia")
        self.assertCodigo("id_invalido", ca.validar_caso, dict(caso, id=ajeno))
        self.assertCodigo("id_invalido", ca.validar_adjunto, dict(caso["adjuntos"][0], id=ajeno))
        self.assertCodigo("id_invalido", ca.validar_hallazgo, dict(caso["hallazgos"][0], id=ajeno))
        self.assertCodigo("id_invalido", ca.validar_evidencia, _evidencia(id=ca.nuevo_id("caso")))
        self.assertCodigo("id_invalido", ca.nuevo_hallazgo, "motor_caido", "x", [ca.nuevo_id("hallazgo")])


class TestPrivacidad(_Base):
    def _sin_fugas(self, texto: str, fragmentos):
        for fragmento in fragmentos:
            self.assertNotIn(fragmento, texto)
        self.assertFalse([c for c in texto if ord(c) < 32 or 127 <= ord(c) < 160], repr(texto))

    def test_el_resumen_se_guarda_redactado_en_cada_clase(self):
        for clase, (sucio, fragmentos) in PRIVADOS.items():
            with self.subTest(clase):
                for resumen in (ca.nueva_evidencia("logs", "motor:mlx", sucio)["resumen"],
                                ca.nuevo_hallazgo("desconocida", sucio, [])["resumen"]):
                    self._sin_fugas(resumen, fragmentos)

    def test_validar_dos_veces_no_cambia_nada(self):
        corpus = [sucio for sucio, _ in PRIVADOS.values()] + [
            "Bearer *** una dos tres cuatro cinco seis siete ocho", "x &amp;amp;amp;amp;amp;amp;amp; y",
            "\x1b[31mERROR\x1b[0m en token=abc123def y Bearer zzz999 después de todo esto",
            " ".join(["a:1 token=x"] * 30), "b" * 380 + " 192.168.1.100",
        ]
        for sucio in corpus:
            with self.subTest(sucio[:30]):
                primera = ca.validar_evidencia(_evidencia(resumen=sucio))
                self.assertEqual(ca.validar_evidencia(primera), primera)
                self.assertLessEqual(len(primera["resumen"]), ca.LIMITE_RESUMEN)
                caso = dict(_caso_completo(), evidencias=[primera], hallazgos=[])
                self.assertEqual(ca.parsear_caso(ca.serializar(caso))["evidencias"], [primera])

    def test_redactar_un_bearer_no_se_lleva_el_resto_de_la_frase(self):
        resumen = ca.validar_evidencia(_evidencia(
            resumen="enviado Bearer abcd1234efgh5678 y el servidor contestó que no hay permiso"))["resumen"]
        self.assertEqual(resumen, "enviado <credencial> y el servidor contestó que no hay permiso")

    def test_lo_que_no_converge_se_omite(self):
        with mock.patch.object(ca.privacidad, "sanear_texto", lambda texto: texto + " y"):   # nunca se estabiliza
            self.assertEqual(ca.validar_evidencia(_evidencia(resumen="ruta"))["resumen"], ca.OMITIDO)

    def test_los_identificadores_privados_se_rechazan(self):
        for malo in NO_IDENTIFICADORES:
            with self.subTest(malo=malo):
                for fn, args in ((ca.nuevo_caso, ("diagnostico", malo)),
                                 (ca.nueva_evidencia, ("logs", malo, "x")),
                                 (ca.nueva_capacidad, (malo, ["texto"], 1, True))):
                    error = self.assertCodigo("valor_invalido", fn, *args)
                    self.assertNotIn("alguien", error.mensaje)
                self.assertCodigo("valor_invalido", ca.nueva_capacidad, "qwen4", ["texto"], 1, True,
                                  proveedor=malo)

    def test_los_identificadores_reales_se_admiten(self):
        for modelo in ("qwen4-35b-a3b", "mlx-community/Qwen3.5-35B-A3B-4bit", "unsloth/gpt-oss-120b-GGUF",
                       "Qwen/Qwen3-Coder-480B-A35B-Instruct", "Skywork/SkyReels-V2-I2V-14B",
                       "hf:openai/gpt-oss-20b", "qwen3:8b", "Qwen Image 2.1", "FLUX.2 [dev]", "banco-a24-13"):
            with self.subTest(modelo):
                self.assertEqual(ca.nuevo_caso("diagnostico", modelo)["modelo"], modelo)
        for referencia in ("sha256:" + "0123456789abcdef" * 4, "banco:36", "motor:mlx", "espacio:local",
                           "raiz:modelos", "motor_caido:abc", "servicio:ai.usuario-prueba.mcode-servidor",
                           ca.nuevo_id("adjunto")):
            with self.subTest(referencia):
                self.assertEqual(ca.nueva_evidencia("logs", referencia, "x")["referencia"], referencia)

    def test_ids_en_minusculas_y_revision_fijada(self):
        for modelo in ("skywork-o1-open-llama-3.1-8b", "skyreels-v3-i2v-14b", "sky-t1-32b-preview",
                       "hf-instruct-7b", "hfl-chinese-llama-2-13b", "skywork-multimodalreasoning",
                       "hf:mlx-community/Kokoro-82M-bf16@" + "a71e4d38b2" * 4):
            with self.subTest(modelo):
                self.assertEqual(ca.nuevo_caso("diagnostico", modelo)["modelo"], modelo)
        for malo in ("sk-proj-abc123def456ghi789", "hf-AbCd1234EfGh5678Ij", "hf_corto123",
                     "hf:org/nombre@main", "hf:org/nombre@" + "a" * 39, "org/nombre@" + "a" * 40):
            with self.subTest(malo):
                self.assertCodigo("valor_invalido", ca.nuevo_caso, "diagnostico", malo)
        # La excepción de las palabras es solo del modelo.
        self.assertEqual(ca.nuevo_caso("diagnostico", "sk-open-preview")["modelo"], "sk-open-preview")
        self.assertCodigo("valor_invalido", ca.nueva_evidencia, "logs", "sk-open-preview", "x")

    PEGADOS = (("falloen_192.168.1.10 sin respuesta", "168.1.10"), ("leído_/Users/alguien/ajustes", "alguien"),
               ("leído_/Volumes/DiscoDePrueba/pesos", "DiscoDePrueba"),
               ("claveAKIAABCDEFGHIJKLMNOP rechazada", "ABCDEFGHIJ"), ("xhf_sinteticoNoReal1234567890", "NoReal"),
               ("_sk-sintetico1234567890abcd", "1234567890"), ("xsk-proj-abc123def456ghi789jkl", "def456"),
               ("xBearer abcd1234efgh5678", "efgh5678"), ("_ghp_sinteticoNoReal1234567890", "NoReal"))

    def _resumenes(self, sucio: str):
        return (ca.validar_evidencia(_evidencia(resumen=sucio))["resumen"],
                ca.nuevo_hallazgo("motor_caido", sucio, [])["resumen"])

    def test_un_dato_pegado_a_otra_palabra_no_se_guarda(self):
        for sucio, fragmento in self.PEGADOS:
            with self.subTest(sucio):
                for resumen in self._resumenes(sucio):
                    self.assertNotIn(fragmento, resumen)

    def test_si_el_saneador_lo_dejara_pasar_se_omite_el_resumen(self):
        with mock.patch.object(ca.privacidad, "sanear_texto", lambda texto: texto):
            for sucio, _ in self.PEGADOS:
                with self.subTest(sucio):
                    self.assertEqual(self._resumenes(sucio), (ca.OMITIDO, ca.OMITIDO))

    def test_la_guarda_actua_antes_de_truncar_y_tambien_en_los_nombres(self):
        with mock.patch.object(ca.privacidad, "sanear_texto", lambda texto: texto), \
                mock.patch.object(ca.privacidad, "redactar_secretos", lambda texto: texto):
            largo = "c " * 180 + "xhf_sinteticoNoReal1234567890"
            self.assertEqual(ca.nuevo_hallazgo("motor_caido", largo, [])["resumen"], ca.OMITIDO)
            nombre = ca._redactado("xhf_sinteticoNoReal1234567890.log", ca.privacidad.redactar_secretos, 200)
            self.assertEqual(nombre, ca.OMITIDO)
        self.assertNotIn("NoReal", ca.nuevo_adjunto("log", "xhf_sinteticoNoReal1234567890.log", 1)["nombre"])

    def test_la_guarda_no_omite_prosa_corriente(self):
        for sano in ("disk-usage del volumen al 91 %", "task-runner detenido", "modelo qwen4-35b sin pesos",
                     "versión 3.12.4 del intérprete"):
            with self.subTest(sano):
                self.assertEqual(ca.validar_evidencia(_evidencia(resumen=sano))["resumen"], sano)

    def test_referencia_opaca_y_proveedor_alias(self):
        self.assertCodigo("valor_invalido", ca.nueva_evidencia, "logs", "con espacios", "x")
        self.assertCodigo("valor_invalido", ca.nueva_capacidad, "qwen4", [], 1, False,
                          proveedor="api.openai.com")
        for alias in ("local", "llama.cpp", "OpenAI compatible", "anthropic"):
            self.assertEqual(ca.nueva_capacidad("qwen4", [], 1, False, proveedor=alias)["proveedor"], alias)

    def test_nombre_de_adjunto(self):
        for malo in ("/Users/alguien/log.txt", "a\x00b.log", "a\nb.log", "\u202egol.exe", "..\uff0flog",
                     "alguien\uff0flog", "\u200b"):
            with self.subTest(malo=malo):
                self.assertCodigo("valor_invalido", ca.nuevo_adjunto, "log", malo, 10)
        nombre = ca.nuevo_adjunto("log", "token=abc123def456.log", 10)["nombre"]
        self.assertNotIn("abc123def456", nombre)
        captura = "Captura de pantalla 2026-12-08 a las 12.30.45.png"
        self.assertEqual(ca.nuevo_adjunto("captura", captura, 10)["nombre"], captura)


class TestCapacidad(_Base):
    def test_capacidad_dentro_del_caso_se_valida(self):
        caso = dict(_caso_completo(), capacidad={"modelo": "qwen4", "modalidades": ["texto"],
                                                 "contexto": 8192, "local": True})
        self.assertEqual(ca.validar_caso(caso)["capacidad"]["proveedor"], None)
        error = self.assertCodigo("clave_extra", ca.validar_caso,
                                  dict(caso, capacidad=dict(caso["capacidad"], endpoint="x")))
        self.assertIn("capacidad", error.mensaje)

    def test_valores_no_admitidos(self):
        for modalidades, contexto, local in ((["texto", "texto"], 1, True), (["audio"], 1, True),
                                             ("texto", 1, True), (["texto"], -1, True),
                                             (["texto"], 1.5, True), (["texto"], 1, "sí")):
            with self.subTest(modalidades=modalidades, contexto=contexto, local=local):
                self.assertCodigo("valor_invalido", ca.validar_capacidad,
                                  {"modelo": "qwen4", "modalidades": modalidades, "contexto": contexto,
                                   "local": local})
        self.assertCodigo("campo_faltante", ca.validar_capacidad, {"modelo": "qwen4"})


class TestLimites(_Base):
    def test_longitudes_en_su_frontera(self):
        nombre = "l" * ca.LIMITE_NOMBRE
        self.assertEqual(ca.nuevo_adjunto("log", nombre, 1)["nombre"], nombre)
        self.assertCodigo("limite_excedido", ca.nuevo_adjunto, "log", nombre + "x", 1)
        resumen = "r" * ca.LIMITE_RESUMEN
        self.assertEqual(ca.validar_evidencia(_evidencia(resumen=resumen))["resumen"], resumen)
        self.assertCodigo("limite_excedido", ca.validar_evidencia, _evidencia(resumen=resumen + "r"))
        self.assertCodigo("limite_excedido", ca.nuevo_adjunto, "log", "a.log", ca.LIMITE_ENTERO + 1)

    def test_recuento_de_adjuntos_y_citas(self):
        caso = _caso_completo()
        adjuntos = [ca.nuevo_adjunto("log", f"l{i}.log", i) for i in range(ca.LIMITE_ADJUNTOS)]
        self.assertEqual(len(ca.validar_caso(dict(caso, adjuntos=adjuntos))["adjuntos"]), ca.LIMITE_ADJUNTOS)
        self.assertCodigo("limite_excedido", ca.validar_caso,
                          dict(caso, adjuntos=adjuntos + [ca.nuevo_adjunto("log", "x.log", 1)]))
        ids = [ca.nuevo_id("evidencia") for _ in range(ca.LIMITE_CITAS + 1)]
        self.assertCodigo("limite_excedido", ca.nuevo_hallazgo, "desconocida", "x", ids)

    def test_el_caso_mas_grande_cabe_en_el_tope_de_entrada(self):
        resumen = '"' * ca.LIMITE_RESUMEN   # cada comilla ocupa dos caracteres en JSON
        evidencias = [_evidencia(referencia="r" * ca.LIMITE_REFERENCIA, resumen=resumen)
                      for _ in range(ca.LIMITE_EVIDENCIAS)]
        citas = [e["id"] for e in evidencias[:ca.LIMITE_CITAS]]
        caso = dict(_caso_completo(), evidencias=evidencias,
                    adjuntos=[ca.nuevo_adjunto("log", '"' * ca.LIMITE_NOMBRE, ca.LIMITE_ENTERO)
                              for _ in range(ca.LIMITE_ADJUNTOS)],
                    hallazgos=[ca.nuevo_hallazgo("desconocida", resumen, citas)
                               for _ in range(ca.LIMITE_HALLAZGOS)])
        texto = ca.serializar(caso)
        self.assertLess(len(texto), ca.LIMITE_JSON)
        self.assertEqual(ca.parsear_caso(texto), ca.validar_caso(caso))

    def test_entrada_hostil_a_parsear(self):
        self.assertCodigo("limite_excedido", ca.parsear_caso, " " * ca.LIMITE_JSON + "{}")
        self.assertCodigo("valor_invalido", ca.parsear_caso, "[" * 200_000)
        for texto in ("{no es json", '{"version_contrato": ' + "9" * 10_000 + "}", "null", b"{}"):
            self.assertCodigo("valor_invalido", ca.parsear_caso, texto)


class TestPersistenciaReal(unittest.TestCase):
    def test_guardar_json_y_releer_recupera_el_contrato(self):
        casa = tempfile.mkdtemp(prefix="a24-01-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, casa, True)
        caso = _caso_completo()
        ruta = os.path.join(casa, "caso.json")
        util.guardar_json(ruta, caso)
        self.assertEqual(stat.S_IMODE(os.stat(ruta).st_mode), 0o600)
        self.assertEqual(ca.parsear_caso(json.dumps(util.leer_json(ruta), ensure_ascii=False)), caso)


if __name__ == "__main__":
    unittest.main()
