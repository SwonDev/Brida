"""Perfiles de inferencia, chat de punta a punta y escritura atómica.

Se ejecuta en un subproceso aislado con GESTOR_PRUEBA: ninguna prueba toca el estado
real ni el backend vivo. Los límites son los de cada motor, no una constante única.
El chat se comprueba contra el validador REAL del ejecutor (`vlm_servicio_ejecutor`),
no contra un `enviar` que solo guarda el cuerpo.
"""

from __future__ import annotations

import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
# El aislamiento debe caer bajo la raíz de pruebas que acepta `rutas.py`: un
# directorio personal fijo (o el /tmp del sistema) haría fallar al subproceso.
BASE_PRUEBAS = os.environ.get("GESTOR_PRUEBA") or os.environ.get("BRIDA_TMP")
if not BASE_PRUEBAS:
    try:
        from gestor_modelos import rutas as _rutas

        BASE_PRUEBAS = _rutas.NVME_PRUEBAS
    except Exception:
        BASE_PRUEBAS = os.path.join(tempfile.gettempdir(), "brida-g2")
TMP = (
    os.path.dirname(BASE_PRUEBAS.rstrip("/"))
    if "pruebas-gestor" in BASE_PRUEBAS
    else BASE_PRUEBAS
)

CATALOGO_PRUEBA = {
    "modelos": {
        "m": {"id": "m", "motor": "omlx", "contexto": 262144},
        "g": {"id": "g", "motor": "llamacpp", "contexto": 8192},
        "a": {"id": "a", "motor": "mlx-serve", "contexto": 32768},
    }
}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(f"{TMP}/pruebas-gestor", exist_ok=True)
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_perfiles",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("gestor-g2-", f"{TMP}/pruebas-gestor"),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])
        # Para que `suite_pruebas.analizar` cuente los tests internos reales y no la envoltura omitida.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        self.assertIsNotNone(m_ran, r.stderr[-2000:])
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1))
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, r.stderr[-2000:])
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPerfiles(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import perfiles, rutas

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.p, self.rutas = perfiles, rutas
        os.makedirs(self.rutas.ESTADO, exist_ok=True)
        for nombre in (perfiles.ARCHIVO, "catalogo.json"):
            ruta = (
                self.rutas.estado(nombre)
                if nombre == perfiles.ARCHIVO
                else self.rutas.CATALOGO
            )
            if os.path.exists(ruta):
                os.unlink(ruta)
        with open(self.rutas.CATALOGO, "w", encoding="utf-8") as fh:
            json.dump(CATALOGO_PRUEBA, fh)

    def test_rango_por_motor_y_no_solo_uno_global(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 65536}, "omlx"
        )
        perfil["temperatura"] = 1.4
        ok, error = self.p.validar(perfil, "omlx", contexto_modelo=65536)
        self.assertIsNone(error, ok)
        perfil["temperatura"] = 3.0
        ok, error = self.p.validar(perfil, "omlx", contexto_modelo=65536)
        self.assertIsNone(ok)
        self.assertEqual((error["codigo"], error["campo"]), ("rango", "temperatura"))
        # mlx-serve no admite top-k distinto de 0; un valor válido en llama.cpp se rechaza aquí.
        perfil["temperatura"] = 0.2
        perfil["top_k"] = 40
        self.assertIsNone(self.p.validar(perfil, "llamacpp", contexto_modelo=65536)[1])
        ok, error = self.p.validar(perfil, "mlx-serve", contexto_modelo=65536)
        self.assertIsNone(ok)
        self.assertEqual(error["campo"], "top_k")

    def test_contexto_no_puede_superar_el_del_modelo_y_max_tokens_el_contexto(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 32768}, "omlx"
        )
        perfil["contexto"] = 1048576
        _, error = self.p.validar(perfil, "omlx", contexto_modelo=32768)
        self.assertEqual(error["campo"], "contexto")
        perfil["contexto"] = 32768
        perfil["max_tokens"] = 65536
        _, error = self.p.validar(perfil, "omlx", contexto_modelo=32768)
        self.assertEqual(error["campo"], "max_tokens")

    def test_prompt_y_plantilla_acotados_y_sin_caracteres_de_control(self):
        perfil = self.p.defectos(
            {"id": "g", "motor": "llamacpp", "contexto": 8192}, "llamacpp"
        )
        perfil["sistema"] = "Eres útil.\x00Inyección"
        _, error = self.p.validar(perfil, "llamacpp", contexto_modelo=8192)
        self.assertEqual(error["campo"], "sistema")
        perfil["sistema"] = "Eres útil."
        perfil["plantilla"] = "x" * 20000
        _, error = self.p.validar(perfil, "llamacpp", contexto_modelo=8192)
        self.assertEqual(error["campo"], "plantilla")

    def test_presets_solo_cambian_muestreo_y_origen(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 65536}, "omlx"
        )
        perfil["sistema"] = "Responde en español."
        perfil["plantilla"] = "plantilla del tokenizer"
        creativo = self.p.aplicar_preset(perfil, "creativo")
        self.assertGreater(creativo["temperatura"], perfil["temperatura"])
        self.assertEqual(creativo["sistema"], perfil["sistema"])
        self.assertEqual(creativo["plantilla"], perfil["plantilla"])
        self.assertEqual(creativo["origen"], "preset:creativo")
        preciso = self.p.aplicar_preset(perfil, "preciso")
        self.assertEqual(preciso["temperatura"], 0.0)
        self.assertIsNone(self.p.validar(preciso, "omlx", contexto_modelo=65536)[1])
        with self.assertRaises(self.p.PresetDesconocido):
            self.p.aplicar_preset(perfil, "inexistente")

    def test_defectos_usan_medida_del_modelo_y_declaran_origen(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 131072, "contexto_medido": 65536},
            "omlx",
        )
        self.assertEqual(perfil["contexto"], 65536)
        self.assertEqual(perfil["origen_contexto"], "medido")
        self.assertEqual(perfil["origen"], "recomendado")

    def test_persistencia_atomica_y_rechazo_de_campos_desconocidos(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 32768}, "omlx"
        )
        self.p.guardar("m", perfil)
        estado = self.p.leer()
        self.assertEqual(estado["perfiles"]["m"]["temperatura"], perfil["temperatura"])
        self.assertEqual(
            oct(os.stat(self.rutas.estado(self.p.ARCHIVO)).st_mode & 0o777), "0o600"
        )
        self.p.activar("m")
        # Aserción endurecida: el activo es un id, nunca una lista que acepte «m» o ["m"].
        self.assertEqual(self.p.leer()["activo"], "m")
        self.assertIsInstance(self.p.leer()["activo"], str)
        with open(self.rutas.estado(self.p.ARCHIVO), "w", encoding="utf-8") as fh:
            json.dump(
                {"version_contrato": 1, "perfiles": {"m": {**perfil, "secreto": "x"}}},
                fh,
            )
        estado = self.p.leer()
        self.assertNotIn("m", estado["perfiles"])
        self.assertTrue(estado["descartados"])
        self.p.restablecer("m")
        self.assertNotIn("m", self.p.leer()["perfiles"])

    def test_guardar_conserva_el_tope_del_modelo(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 262144}, "omlx"
        )
        perfil["temperatura"] = 0.65
        guardado, error = self.p.guardar("m", perfil)
        self.assertIsNone(error)
        self.assertEqual(guardado["contexto_modelo"], 262144)
        self.assertEqual(self.p.leer()["perfiles"]["m"]["contexto_modelo"], 262144)

    def _apartados(self) -> list[Path]:
        ruta = Path(self.rutas.estado(self.p.ARCHIVO))
        return sorted(ruta.parent.glob(ruta.name + ".corrupto-*"))

    def test_un_archivo_que_no_se_entiende_se_guarda_aparte_se_dice_y_se_sigue(self):
        ruta = Path(self.rutas.estado(self.p.ARCHIVO))
        perfil = self.p.defectos({"id": "m", "motor": "omlx", "contexto": 32768}, "omlx")
        operaciones = {
            "leer": lambda: self.assertNotIn("error", self.p.leer()),
            "guardar": lambda: self.assertIsNone(self.p.guardar("m", perfil)[1]),
            "activar": lambda: self.assertEqual(self.p.activar("m")[1]["codigo"], "no_encontrado"),
            "restablecer": lambda: self.assertIsNone(self.p.restablecer("m")),
        }
        for danado in (b"{no es json", b"\xff\xfe{}", b"[]", b'{"perfiles": {}}',
                       json.dumps({"version_contrato": 1, "perfiles": ["m"]}).encode()):
            for nombre, operacion in operaciones.items():
                with self.subTest(archivo=danado, operacion=nombre):
                    antes = self._apartados()
                    ruta.write_bytes(danado)
                    operacion()
                    aparte = [r for r in self._apartados() if r not in antes]
                    self.assertEqual([r.read_bytes() for r in aparte], [danado])
                    avisos = json.loads(Path(self.rutas.estado("vigilante.json")).read_text(encoding="utf-8"))["avisos"]
                    self.assertIn(aparte[0].name, avisos[f"apartado:{aparte[0].name}"]["texto"])
                    self.assertIsNone(self.p.guardar("m", perfil)[1])
                    self.assertEqual(list(self.p.leer()["perfiles"]), ["m"])
                    self.assertEqual(len(self._apartados()), len(antes) + 1)

    def test_un_archivo_de_otra_version_no_se_mueve_hasta_que_hay_que_escribir(self):
        ruta = Path(self.rutas.estado(self.p.ARCHIVO))
        perfil = self.p.defectos({"id": "m", "motor": "omlx", "contexto": 32768}, "omlx")
        nuevo = json.dumps({"version_contrato": 2, "perfiles": [{"de": "otra Brida"}]}).encode()
        for nombre, escribir in (("guardar", lambda: self.p.guardar("m", perfil)[1]), ("restablecer", lambda: self.p.restablecer("m"))):
            with self.subTest(operacion=nombre):
                antes = self._apartados()
                ruta.write_bytes(nuevo)
                self.assertEqual((self.p.leer()["perfiles"], "error" in self.p.leer()), ({}, True))
                self.assertEqual(self.p.activar("m")[1]["codigo"], "no_encontrado")
                self.assertEqual(self.p.guardar("m", {"temperatura": 99})[1]["codigo"], "rango")
                self.assertEqual((ruta.read_bytes(), self._apartados()), (nuevo, antes))
                self.assertIsNone(escribir())
                self.assertEqual([r.read_bytes() for r in self._apartados() if r not in antes], [nuevo])
                self.assertNotIn("error", self.p.leer())

    def test_sin_poder_leer_el_archivo_no_se_escribe_encima(self):
        perfil = self.p.defectos({"id": "m", "motor": "omlx", "contexto": 32768}, "omlx")
        self.assertIsNone(self.p.guardar("m", perfil)[1])
        ruta = Path(self.rutas.estado(self.p.ARCHIVO))
        antes = ruta.read_bytes()
        os.chmod(ruta, 0)
        self.addCleanup(os.chmod, ruta, 0o600)
        self.assertIn("error", self.p.leer())
        for fallo in (self.p.guardar("m", perfil)[1], self.p.activar("m")[1], self.p.restablecer("m")):
            self.assertEqual(fallo["codigo"], "lectura")
        os.chmod(ruta, 0o600)
        self.assertEqual(ruta.read_bytes(), antes)
        self.assertEqual(self._apartados(), [])

    def test_la_app_recibe_el_motivo_si_los_perfiles_no_se_pueden_leer(self):
        from gestor_modelos import app_api_ordenes_servicios as ordenes

        def pedir():
            return ordenes._despachar_perfiles(["perfiles", "--json"])

        perfil = self.p.defectos({"id": "m", "motor": "omlx", "contexto": 32768}, "omlx")
        self.assertIsNone(self.p.guardar("m", perfil)[1])
        sano = pedir()
        self.assertEqual((sano["estado"], sano["error"], "aviso" in sano), ("ok", None, False))
        self.assertNotIn("sin_modelo", sano)
        ruta = Path(self.rutas.estado(self.p.ARCHIVO))
        os.chmod(ruta, 0)
        self.addCleanup(os.chmod, ruta, 0o600)
        fallo = pedir()
        self.assertEqual((fallo["estado"], fallo["error"]["codigo"], fallo["error"]["campo"]), ("error", "lectura", "archivo"))
        self.assertIn("PermissionError", fallo["error"]["mensaje"])
        self.assertNotIn("perfiles", fallo)

        # El de un modelo que ya no está no sale en la lista, pero no se pierde de vista.
        os.chmod(ruta, 0o600)
        guardado = json.loads(ruta.read_text(encoding="utf-8"))
        guardado["perfiles"]["ya-no-esta"] = guardado["perfiles"]["m"]
        ruta.write_text(json.dumps(guardado), encoding="utf-8")
        respuesta = pedir()
        self.assertNotIn("ya-no-esta", [fila["id"] for fila in respuesta["perfiles"]])
        self.assertEqual([fila["id"] for fila in respuesta["sin_modelo"]], ["ya-no-esta"])
        self.assertEqual(respuesta["sin_modelo"][0]["perfil"]["temperatura"], perfil["temperatura"])

        # Con los de otra versión se puede trabajar: la lista sigue y el motivo va aparte.
        ruta.write_text(json.dumps({"version_contrato": 2, "perfiles": {}}), encoding="utf-8")
        otra = pedir()
        self.assertEqual((otra["estado"], otra["error"], otra["aviso"]["codigo"]), ("ok", None, "otra_version"))
        self.assertIn("m", [fila["id"] for fila in otra["perfiles"]])

    def test_parametros_para_chat_y_harness_omiten_campos_no_admits(self):
        perfil = self.p.defectos(
            {"id": "a", "motor": "mlx-serve", "contexto": 32768}, "mlx-serve"
        )
        perfil["top_k"] = 0
        perfil["sistema"] = "Responde breve."
        self.p.guardar("a", perfil)
        self.p.activar("a")
        params = self.p.parametros_para(
            "a", {"id": "a", "motor": "mlx-serve", "contexto": 32768}
        )
        self.assertEqual(params["temperatura"], perfil["temperatura"])
        self.assertEqual(params["sistema"], "Responde breve.")
        self.assertNotIn("top_k", params)
        self.assertIn("plantilla", params)

    # --- Bloqueantes ---------------------------------

    def test_ejecutor_acepta_y_valida_todos_los_campos_del_perfil(self):
        from gestor_modelos import vlm_servicio_ejecutor as ej

        cuerpo = {
            "mensajes": [{"rol": "usuario", "texto": "hola", "imagenes": []}],
            "razonamiento": "off",
            "stream": False,
            "perfil": {
                "temperatura": 0.1,
                "top_p": 0.8,
                "top_k": 0,
                "repeticion": 1.05,
                "min_p": 0.05,
                "semilla": 42,
                "presencia": 0.2,
                "frecuencia": -0.1,
                "contexto": 32768,
                "max_tokens": 4096,
                "sistema": "Responde breve.",
                "plantilla": "",
            },
        }
        validado = ej.validar(cuerpo, contexto=32768)
        self.assertEqual(validado["temperatura"], 0.1)
        self.assertEqual(validado["max_tokens"], 4096)
        self.assertEqual(validado["top_p"], 0.8)
        self.assertEqual(validado["min_p"], 0.05)
        self.assertEqual(validado["semilla"], 42)
        self.assertEqual((validado["presencia"], validado["frecuencia"]), (0.2, -0.1))
        # El máximo de tokens se mide contra el contexto efectivo del modelo,
        # no contra una cifra fija de 65 536.
        with self.assertRaises(ValueError):
            ej.validar({**cuerpo, "max_tokens": 70000}, contexto=32768)
        self.assertEqual(
            ej.validar({**cuerpo, "max_tokens": 70000}, contexto=131072)["max_tokens"],
            70000,
        )
        with self.assertRaises(ValueError):
            ej.validar({**cuerpo, "temperatura": 3.0})
        with self.assertRaises(ValueError):
            ej.validar({**cuerpo, "campo_fantasma": 1})

    def test_max_tokens_se_topan_al_contexto_publicado_por_el_modelo(self):
        from gestor_modelos import vlm_servicio_ejecutor as ej

        config = {"text_config": {"max_position_embeddings": 32768}}
        contexto = ej._contexto_modelo(config)
        self.assertEqual(contexto, 32768)
        cuerpo = {
            "mensajes": [{"rol": "usuario", "texto": "hola"}],
            "max_tokens": 60000,
        }
        with self.assertRaises(ValueError):
            ej.validar(cuerpo, contexto=contexto)
        self.assertEqual(
            ej.validar({**cuerpo, "max_tokens": 8192}, contexto=contexto)["max_tokens"],
            8192,
        )

    def test_rangos_del_ejecutor_espejan_a_los_de_perfiles(self):
        from gestor_modelos import vlm_servicio_ejecutor as ej

        limites = self.p.limites("mlx-vlm")
        for campo in (
            "temperatura",
            "top_p",
            "top_k",
            "repeticion",
            "min_p",
            "semilla",
            "presencia",
            "frecuencia",
            "max_tokens",
        ):
            self.assertEqual(tuple(ej.LIMITES[campo]), tuple(limites[campo]), campo)

    def test_opciones_generacion_respeta_la_version_del_motor(self):
        from gestor_modelos import vlm_servicio_ejecutor as ej

        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 262144}, "omlx"
        )
        perfil.update(min_p=0.05, semilla=42, presencia=0.3, frecuencia=-0.2)

        def motor_antiguo(
            modelo, procesador, prompt, imagenes, max_tokens, temperature, verbose
        ):
            return None

        def motor_nuevo(**kwargs):
            return None

        self.assertEqual(ej.opciones_generacion(motor_antiguo, perfil), {})
        opciones = ej.opciones_generacion(motor_nuevo, perfil)
        self.assertEqual(
            (opciones["top_p"], opciones["min_p"], opciones["seed"]), (0.9, 0.05, 42)
        )
        self.assertEqual(
            (opciones["presence_penalty"], opciones["frequency_penalty"]), (0.3, -0.2)
        )
        perfil["semilla"] = -1
        self.assertNotIn("seed", ej.opciones_generacion(motor_nuevo, perfil))

    def test_chat_entrega_al_ejecutor_real_un_cuerpo_que_valida(self):
        """El cuerpo que `vlm_servicio.chat` envía pasa por `ejecutor.validar` de verdad."""
        from gestor_modelos import vlm_servicio, vlm_servicio_ejecutor as ej

        servicio = {
            "estado": "activo",
            "url": "http://127.0.0.1:1/v1/chat",
            "token": "t",
            "modelo": "m",
        }
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 262144}, "omlx"
        )
        perfil["temperatura"] = 0.1
        perfil["top_p"] = 0.8
        perfil["max_tokens"] = 4096
        perfil["sistema"] = "Responde breve."
        datos = {
            "version_contrato": 1,
            "modelo": "m",
            "mensajes": [{"rol": "usuario", "texto": "hola"}],
            "perfil": perfil,
        }
        enviado = {}

        def enviar(url, token, cuerpo):
            enviado.update(cuerpo)
            # Aquí está la prueba: el validador real del ejecutor acepta el cuerpo.
            ej.validar(cuerpo, contexto=32768)
            return 200, {"respuesta": "ok", "guarda_contenido": False}

        with mock.patch.object(vlm_servicio, "iniciar", return_value=servicio):
            salida = vlm_servicio.chat(datos, enviar=enviar)
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertNotIn("perfil", enviado)
        self.assertEqual(
            (enviado["temperatura"], enviado["max_tokens"], enviado["sistema"]),
            (0.1, 4096, "Responde breve."),
        )
        for campo in (
            "top_p",
            "top_k",
            "repeticion",
            "min_p",
            "semilla",
            "presencia",
            "frecuencia",
            "plantilla",
        ):
            self.assertIn(campo, enviado)

    def test_campos_nuevos_viajan_en_el_perfil_y_en_parametros(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 262144}, "omlx"
        )
        for campo in ("min_p", "semilla", "presencia", "frecuencia"):
            self.assertIn(campo, perfil)
        perfil["min_p"] = 0.05
        perfil["semilla"] = 42
        perfil["presencia"] = 0.3
        perfil["frecuencia"] = -0.2
        guardado, error = self.p.guardar("m", perfil)
        self.assertIsNone(error)
        self.assertEqual(guardado["semilla"], 42)
        _, error = self.p.validar({**perfil, "min_p": 2.0}, "omlx", 262144)
        self.assertEqual((error["codigo"], error["campo"]), ("rango", "min_p"))
        params = self.p.parametros_para(
            "m", {"id": "m", "motor": "omlx", "contexto": 262144}
        )
        self.assertEqual(params["min_p"], 0.05)
        self.assertEqual(params["semilla"], 42)
        self.assertEqual((params["presencia"], params["frecuencia"]), (0.3, -0.2))

    def test_se_parte_de_lo_que_recomienda_el_autor_porque_es_con_lo_que_arranca_el_motor(self):
        base = {"motor": "omlx", "contexto": 4096}
        suyo = {"temperature": 1.0, "top_p": 0.95, "top_k": 64, "ajeno": 3}
        filas = {f["id"]: f for f in self.p.listado({"a": {**base, "sampling": suyo}, "b": base, "c": {**base, "sampling": {}}})["perfiles"]}
        self.assertEqual(filas["a"]["autor"], {"temperatura": 1.0, "top_p": 0.95, "top_k": 64})
        self.assertIsNone(filas["b"]["autor"])
        self.assertIsNone(filas["c"]["autor"])
        self.assertEqual([filas[f]["perfil"]["temperatura"] for f in "abc"], [1.0, 0.2, 0.2])
        self.assertEqual(self.p.parametros_para("a", {**base, "sampling": suyo})["temperatura"], 1.0)
        # Solo lo guarda la ficha de otro de sus motores: el modelo es el mismo.
        otro = {**base, "motor": "splash", "motores": {"splash": {}, "llamacpp": {"sampling": suyo}}}
        self.assertEqual(self.p.parametros_para("a", otro)["temperatura"], 1.0)

    def test_la_fuente_del_muestreo_del_autor_se_dice_y_se_hereda_del_motor_que_lo_trae(self):
        base = {"motor": "omlx", "contexto": 4096}
        suyo = {"temperature": 1.0}
        casos = {
            "a": {**base, "sampling": suyo, "sampling_fuente": "generation_config"},
            "b": {**base, "sampling": suyo, "sampling_fuente": "gguf"},
            "c": {**base, "sampling": suyo,
                  "sampling_fuente": "ficha del modelo, extraído por un modelo local (rangos validados)"},
            "d": {**base, "sampling": suyo},
            "e": base,
        }
        filas = {f["id"]: f for f in self.p.listado(casos)["perfiles"]}
        self.assertEqual({i: filas[i]["autor_fuente"] for i in "abcde"},
                         {"a": "generation_config", "b": "gguf", "c": "ficha", "d": "generation_config", "e": None})
        otro = {**base, "motor": "splash",
                "motores": {"splash": {}, "llamacpp": {"sampling": suyo, "sampling_fuente": "gguf"}}}
        self.assertEqual(self.p.del_autor_fuente(otro), "gguf")
        self.assertIsNone(self.p.del_autor_fuente(base))

    def test_guardar_exige_id_del_catalogo_y_deriva_motor_y_contexto(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 262144}, "omlx"
        )
        self.p.guardar("m", perfil)
        # El id debe existir en el catálogo, aunque tenga forma válida.
        guardado, error = self.p.guardar("modelo-inexistente", perfil)
        self.assertIsNone(guardado)
        self.assertEqual(error["codigo"], "modelo")
        # motor y contexto_modelo vienen del catálogo, nunca del cliente.
        manipulado = {**perfil, "motor": "llamacpp", "contexto_modelo": 999999}
        guardado, error = self.p.guardar("m", manipulado)
        self.assertIsNone(error)
        self.assertEqual(guardado["motor"], "omlx")
        self.assertEqual(guardado["contexto_modelo"], 262144)

    def test_el_contexto_llega_hasta_el_del_modelo_en_cualquier_motor(self):
        for motor in ("omlx", "llamacpp", "splash"):
            with self.subTest(motor):
                perfil = {**self.p.defectos({"id": "m", "motor": motor, "contexto": 1_048_576}, motor), "contexto": 524_288}
                valido, error = self.p.validar(perfil, motor, 1_048_576)
                self.assertIsNone(error)
                self.assertEqual(valido["contexto"], 524_288)
                _, error = self.p.validar(perfil, motor, 262_144)
                self.assertEqual((error["codigo"], error["campo"]), ("rango", "contexto"))

    def test_tope_de_numero_de_perfiles(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 262144}, "omlx"
        )
        with mock.patch.object(self.p, "MAX_PERFILES", 1):
            self.assertIsNone(self.p.guardar("m", perfil)[1])
            guardado, error = self.p.guardar("a", perfil)
            self.assertIsNone(guardado)
            self.assertEqual(error["codigo"], "limite")

    def test_atomicidad_si_falla_la_escritura_a_mitad(self):
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 262144}, "omlx"
        )
        otro = self.p.defectos(
            {"id": "a", "motor": "mlx-serve", "contexto": 32768}, "mlx-serve"
        )
        self.p.guardar("m", perfil)
        antes = self.rutas.estado(self.p.ARCHIVO)
        contenido = open(antes, "rb").read()
        with mock.patch.object(self.p.json, "dump", side_effect=OSError("disco lleno")):
            guardado, error = self.p.guardar("a", otro)
        self.assertIsNone(guardado)
        self.assertEqual(error["codigo"], "escritura")
        self.assertEqual(open(antes, "rb").read(), contenido)
        self.assertFalse(
            [
                x
                for x in os.listdir(os.path.dirname(antes))
                if x.startswith(".perfiles-")
            ]
        )
        # Segundo fallo: `os.replace` se cae justo al conmutar el archivo.
        with mock.patch.object(self.p.os, "replace", side_effect=OSError("replace")):
            guardado, error = self.p.guardar("a", otro)
        self.assertIsNone(guardado)
        self.assertEqual(error["codigo"], "escritura")
        self.assertEqual(open(antes, "rb").read(), contenido)

    def test_limite_de_stdin_de_perfiles_alineado_con_swift(self):
        from gestor_modelos import app_api

        # Swift fija 64 KiB para las seis órdenes de perfiles; Python debe usar el mismo tope.
        self.assertEqual(app_api.MAX_ENTRADA_PERFILES, 64 * 1024)
        texto = "x" * (64 * 1024 + 1)
        with self.assertRaises(app_api.EntradaDemasiadoGrande):
            app_api._leer_json_limitado(
                io.StringIO(texto), limite=app_api.MAX_ENTRADA_PERFILES
            )
        perfil = self.p.defectos(
            {"id": "m", "motor": "omlx", "contexto": 262144}, "omlx"
        )
        # 24 000 caracteres escapados (48 KiB) caben en 64 KiB pero no en 32 KiB.
        perfil["sistema"] = "x\n" * 4_000
        perfil["plantilla"] = "y\n" * 8_000
        cuerpo = json.dumps({"version_contrato": 1, "id": "m", "perfil": perfil})
        self.assertGreater(len(cuerpo), 32 * 1024)
        self.assertLess(len(cuerpo), 64 * 1024)
        salida = app_api.despachar(
            ["perfiles", "guardar", "--json-stdin"], stdin=io.StringIO(cuerpo)
        )
        self.assertEqual(salida["estado"], "ok", salida)
        self.assertEqual(self.p.leer()["perfiles"]["m"]["semilla"], -1)

    def test_contrato_json_cerrado(self):
        respuesta = self.p.listado(
            {"m": {"id": "m", "motor": "omlx", "contexto": 32768}}
        )
        self.assertEqual(respuesta["version_contrato"], 1)
        self.assertIsNone(respuesta["error"])
        self.assertEqual(respuesta["perfiles"][0]["id"], "m")
        self.assertEqual(
            [x["nombre"] for x in respuesta["presets"]],
            ["equilibrado", "preciso", "creativo", "codigo"],
        )


if __name__ == "__main__":
    unittest.main()
