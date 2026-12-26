"""TDD: contrato de solo lectura de registros y endpoints reales de Motores.

Seams probados, acordados antes de escribir las pruebas:

* `logs_servidor.leer`: lee una cola de log acotada y devuelve líneas redactadas.
  No comprueba la implementación del tail, solo el resultado observable.
* `logs_servidor.redactar`: pureza sobre texto con secretos. No cubre el archivo.
* `endpoints.descubrir`: deriva URLs del snapshot real y del registro de instancias.
  No lanza procesos ni abre puertos: `json_local` se inyecta.
* `app_api.despachar` y `estado_app`: sobre contractual de la app.

    cd <borrador> && GESTOR_PRUEBA=<sandbox> GESTOR_LIB=$PWD \
      python3 -m unittest gestor_modelos.pruebas.test_logs_endpoints -v
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import app_api, claves_motor, endpoints, logs_servidor  # noqa: E402


class TestRedaccion(unittest.TestCase):
    def test_redacta_authorization_y_tokens_antes_de_mostrar(self):
        linea = (
            "GET /v1/chat Authorization: Bearer sk-abc123DEF456xyz "
            "api_key=hf_secret123 access_token=otro-secreto"
        )
        resultado = logs_servidor.redactar(linea)
        self.assertNotIn("sk-abc123DEF456xyz", resultado)
        self.assertNotIn("hf_secret123", resultado)
        self.assertNotIn("otro-secreto", resultado)
        self.assertIn("[REDACTADO]", resultado)
        self.assertIn("GET /v1/chat", resultado)

    def test_redacta_clave_json_cookie_y_credenciales_de_url(self):
        linea = (
            '{"token": "abc123456789", "clave": "s3cr3to"} '
            "Cookie: session=xyz987654 https://user:pass@localhost/v1?key=llave123"
        )
        resultado = logs_servidor.redactar(linea)
        for secreto in ("abc123456789", "s3cr3to", "xyz987654", "pass", "llave123"):
            self.assertNotIn(secreto, resultado)
        self.assertIn("[REDACTADO]", resultado)

    def test_no_toca_lineas_sin_secretos(self):
        linea = "[12:00:01] inkling-2-mini: sirviendo 18 tok/s"
        self.assertEqual(logs_servidor.redactar(linea), linea)


class TestColaLogs(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.servicios = Path(self.tmp.name) / "servicios"
        self.servicios.mkdir()
        self.raices = (self.tmp.name,)
        self.instancias = {
            "mcode": {
                "puerto": 8790,
                "backend": 8791,
                "log": str(Path(self.tmp.name) / "mcode.log"),
            }
        }

    def test_devuelve_ultimas_lineas_y_redacta(self):
        ruta = self.servicios / "inkling-2-mini.log"
        ruta.write_text(
            "\n".join(
                [f"linea {i}" for i in range(10)]
                + ["Authorization: Bearer sk-secreto123456"]
            ),
            encoding="utf-8",
        )
        resultado = logs_servidor.leer(
            "inkling-2-mini",
            3,
            instancias=self.instancias,
            servicios=str(self.servicios),
            raices=self.raices,
        )
        self.assertEqual(resultado["estado"], "ok")
        self.assertEqual(resultado["lineas_devueltas"], 3)
        self.assertEqual(
            resultado["lineas"], ["linea 8", "linea 9", "Authorization: [REDACTADO]"]
        )
        self.assertEqual(resultado["origen"], "servicio")
        self.assertTrue(resultado["redaccion"]["aplicada"])
        self.assertNotIn("sk-secreto123456", json.dumps(resultado, ensure_ascii=False))

    def test_instancia_usa_la_ruta_del_registro_y_limita_el_tamano(self):
        ruta = Path(self.instancias["mcode"]["log"])
        ruta.write_bytes(b"x" * (logs_servidor.MAX_BYTES + 5000))
        resultado = logs_servidor.leer(
            "mcode",
            logs_servidor.MAX_LINEAS + 50,
            instancias=self.instancias,
            servicios=str(self.servicios),
            raices=self.raices,
        )
        self.assertEqual(resultado["origen"], "instancia")
        self.assertEqual(resultado["ruta"], os.path.realpath(str(ruta)))
        self.assertLessEqual(resultado["bytes_leidos"], logs_servidor.MAX_BYTES)
        self.assertLessEqual(resultado["lineas_devueltas"], logs_servidor.MAX_LINEAS)
        self.assertTrue(resultado["truncado"])

    def test_linea_muy_larga_se_recorta(self):
        (self.servicios / "larga.log").write_text(
            "a" * 9000 + "\nfin\n", encoding="utf-8"
        )
        resultado = logs_servidor.leer(
            "larga",
            2,
            instancias=self.instancias,
            servicios=str(self.servicios),
            raices=self.raices,
        )
        self.assertTrue(
            any(
                len(x) <= logs_servidor.MAX_LONGITUD_LINEA + 40
                for x in resultado["lineas"]
            )
        )

    def test_servidor_desconocido_y_nombre_con_barra_se_rechazan(self):
        for nombre in ("no-existe", "../vector", "servicio/otro"):
            with self.assertRaises(ValueError):
                logs_servidor.leer(
                    nombre,
                    10,
                    instancias=self.instancias,
                    servicios=str(self.servicios),
                )

    def test_archivo_inexistente_da_estado_vacio(self):
        instancias = {
            **self.instancias,
            "sin-log": {"log": str(Path(self.tmp.name) / "sin-log.log")},
        }
        resultado = logs_servidor.leer(
            "sin-log",
            10,
            instancias=instancias,
            servicios=str(self.servicios),
            raices=self.raices,
        )
        self.assertEqual(resultado["estado"], "vacio")
        self.assertEqual(resultado["lineas"], [])


class TestEndpoints(unittest.TestCase):
    def setUp(self):
        self.catalogo = {
            "inkling-2-mini": {
                "puerto": 8890,
                "propio": True,
                "motor": "mtplx",
                "servicio": "inkling-2-mini",
            },
            "qwen3.5-0.8b": {
                "puerto": 8891,
                "propio": True,
                "motor": "mlx",
                "servicio": "qwen3.5-0.8b",
            },
        }
        self.instancias = {"mcode": (8790, 8791)}
        self.snapshot = {
            "modelos": [
                {"id": "inkling-2-mini", "activo": True, "motor": "mtplx"},
                {"id": "qwen3.5-0.8b", "activo": False, "motor": "mlx"},
            ]
        }

    def test_solo_publica_servidores_vivos_con_puerto_real(self):
        salud = {8790: {"modelo": "qwen3.5-0.8b"}, 8890: {"modelo": "inkling-2-mini"}}
        resultado = endpoints.descubrir(
            self.snapshot,
            catalogo=self.catalogo,
            instancias=self.instancias,
            json_local=lambda p, r, espera: salud.get(p),
        )
        self.assertEqual(
            [(x["id"], x["puerto"], x["origen"]) for x in resultado],
            [("qwen3.5-0.8b", 8790, "compartido"), ("inkling-2-mini", 8890, "propio")],
        )
        self.assertTrue(
            all(
                x["base_url"] == f"http://127.0.0.1:{x['puerto']}/v1" for x in resultado
            )
        )
        self.assertEqual(resultado[0]["instancia"], "mcode")

    def test_un_motor_con_clave_se_publica_por_el_gestor(self):
        catalogo = {"a": {"puerto": 8890, "motor": "llamacpp"}, "b": {"puerto": 8891, "motor": "mlx"}}
        claves_motor.guardar_token(8890, "clave")
        self.addCleanup(claves_motor.borrar_token, 8890)
        resultado = endpoints.descubrir({"modelos": [{"id": i, "activo": True} for i in catalogo]}, catalogo=catalogo,
                                        instancias={}, json_local=lambda *_a: None)
        self.assertEqual([(e["puerto"], e["base_url"]) for e in resultado],
                         [(8890, "http://127.0.0.1:8790/v1"), (8891, "http://127.0.0.1:8891/v1")])

    def test_sin_servidores_activos_devuelve_lista_vacia(self):
        inactivo = {
            "modelos": [{**m, "activo": False} for m in self.snapshot["modelos"]]
        }
        resultado = endpoints.descubrir(
            inactivo,
            catalogo=self.catalogo,
            instancias=self.instancias,
            json_local=lambda *a: None,
        )
        self.assertEqual(resultado, [])

    def test_no_publica_puertos_inventados_por_un_catalogo_sin_espec(self):
        cat = {"raro": {"propio": True}}
        snapshot = {"modelos": [{"id": "raro", "activo": True}]}
        self.assertEqual(
            endpoints.descubrir(
                snapshot, catalogo=cat, instancias={}, json_local=lambda *a: None
            ),
            [],
        )


class TestContratoApp(unittest.TestCase):
    def test_despachar_logs_devuelve_sobre_y_respeta_limite(self):
        with mock.patch.object(
            logs_servidor, "leer", return_value={"estado": "ok", "lineas": []}
        ) as leer:
            salida = app_api.despachar(["logs", "mcode", "--lineas", "40", "--json"])
        self.assertEqual(salida["estado"], "ok")
        leer.assert_called_once_with("mcode", 40)

    def test_despachar_logs_rechaza_lineas_fuera_de_rango(self):
        salida = app_api.despachar(["logs", "mcode", "--lineas", "99999", "--json"])
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "entrada")
        self.assertNotIn("99999", salida["error"]["mensaje"])

    def test_estado_app_anade_endpoints_sin_romper_el_contrato(self):
        base = {"wired_gib": 1.0, "ram_total_gib": 128.0, "modelos": [], "sueltos": []}
        with mock.patch.object(endpoints, "descubrir", return_value=[]) as descubrir:
            con = app_api.estado_app(
                snapshot=lambda: base,
                ahora=lambda: "2026-01-01T00:00:00+00:00",
                vigilante_mtime=lambda: None,
            )
            descubrir.assert_called_once_with(base)
        self.assertEqual(con["endpoints"], [])
        self.assertEqual(con["fuente"], "estado_menu")
        with mock.patch.object(
            endpoints, "descubrir", return_value=[{"id": "x", "puerto": 1}]
        ):
            con2 = app_api.estado_app(
                snapshot=lambda: base,
                ahora=lambda: "2026-01-01T00:00:00+00:00",
                vigilante_mtime=lambda: None,
            )
        self.assertEqual(con2["endpoints"], [{"id": "x", "puerto": 1}])


class TestRedaccionRonda2(unittest.TestCase):
    """Banderas con espacio, JSON íntegro y cabeceras, sin secretos."""

    def test_flags_con_espacio_y_igual_se_redactan(self):
        linea = "mcode --token abc123SECRETO --api-key SECRETOXYZ123 --access-token Otro456Seguro"
        resultado = logs_servidor.redactar(linea)
        for secreto in ("abc123SECRETO", "SECRETOXYZ123", "Otro456Seguro"):
            self.assertNotIn(secreto, resultado)
        self.assertIn("--token", resultado)
        self.assertIn("--api-key", resultado)

    def test_json_conserva_comillas_y_sigue_siendo_valido(self):
        linea = '{"api_key": "SECRETO789", "token": "CLAVE456", "ok": true}'
        resultado = logs_servidor.redactar(linea)
        self.assertNotIn("SECRETO789", resultado)
        self.assertNotIn("CLAVE456", resultado)
        objeto = json.loads(resultado)
        self.assertEqual(objeto["api_key"], logs_servidor.MARCA_REDACCION)
        self.assertEqual(objeto["token"], logs_servidor.MARCA_REDACCION)
        self.assertTrue(objeto["ok"])

    def test_cabeceras_authorization_en_varias_formas(self):
        for linea in (
            "Authorization: Bearer sk-abc123DEF456xyz resto",
            "authorization: token=abcd1234EFGH",
            "AUTHORIZATION: SECRETO-987654",
        ):
            resultado = logs_servidor.redactar(linea)
            for secreto in ("sk-abc123DEF456xyz", "abcd1234EFGH", "SECRETO-987654"):
                self.assertNotIn(secreto, resultado)
            self.assertIn(logs_servidor.MARCA_REDACCION, resultado)
        self.assertIn(
            "resto",
            logs_servidor.redactar("Authorization: Bearer sk-abc123DEF456xyz resto"),
        )

    def test_cabecera_basic_no_deja_la_credencial(self):
        linea = "authorization: Basic dXNlcjpwYXNz restante"
        resultado = logs_servidor.redactar(linea)
        self.assertNotIn("dXNlcjpwYXNz", resultado)
        self.assertIn(logs_servidor.MARCA_REDACCION, resultado)
        self.assertIn("restante", resultado)

    def test_redaccion_es_idempotente(self):
        linea = 'Authorization: Bearer sk-abc123DEF456xyz {"token": "CLAVE456"}'
        una = logs_servidor.redactar(linea)
        self.assertEqual(logs_servidor.redactar(una), una)


class TestRedaccionResidual(unittest.TestCase):
    """Fugas conocidas, una prueba por caso."""

    def test_authorization_entre_comillas_dobles(self):
        resultado = logs_servidor.redactar('Authorization: "Bearer X"')
        self.assertNotIn("X", resultado)
        self.assertEqual(resultado, 'Authorization: "[REDACTADO]"')

    def test_authorization_entre_comillas_simples(self):
        resultado = logs_servidor.redactar("'Authorization': 'Bearer X'")
        self.assertNotIn("Bearer X", resultado)
        self.assertEqual(resultado, "'Authorization': '[REDACTADO]'")

    def test_claves_con_prefijo_y_igual(self):
        resultado = logs_servidor.redactar("OPENAI_API_KEY=X MI-TOKEN=Y HF_TOKEN=Z")
        for secreto in ("X", "Y", "Z"):
            self.assertNotIn("=" + secreto, resultado)
        self.assertIn("OPENAI_API_KEY", resultado)
        self.assertIn("MI-TOKEN", resultado)
        self.assertEqual(resultado.count(logs_servidor.MARCA_REDACCION), 3)

    def test_valor_entrecomillado_con_espacios(self):
        resultado = logs_servidor.redactar(
            "token: 'clave con espacios secreta' y después texto"
        )
        self.assertNotIn("clave con espacios secreta", resultado)
        self.assertIn("'[REDACTADO]'", resultado)
        self.assertIn("y después texto", resultado)

    def test_bearer_suelto_sin_cabecera(self):
        resultado = logs_servidor.redactar("reintento Bearer CLAVE-SUELTA-123 final")
        self.assertNotIn("CLAVE-SUELTA-123", resultado)
        self.assertIn("Bearer [REDACTADO]", resultado)
        self.assertIn("final", resultado)

    def test_los_cinco_casos_siguen_siendo_idempotentes(self):
        lineas = (
            'Authorization: "Bearer X"',
            "'Authorization': 'Bearer X'",
            "OPENAI_API_KEY=X",
            "token: 'clave con espacios'",
            "Bearer X",
        )
        for linea in lineas:
            una = logs_servidor.redactar(linea)
            self.assertEqual(logs_servidor.redactar(una), una)


class TestConfinamientoRonda2(unittest.TestCase):
    """El campo `log` del registro nunca elige una ruta arbitraria."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.raiz = Path(self.tmp.name)
        self.servicios = self.raiz / "servicios"
        self.servicios.mkdir()
        (self.servicios / "mcode.log").write_text("una\ndos\n", encoding="utf-8")

    def test_acepta_log_conocido_dentro_de_las_raices(self):
        registrado = self.raiz / "mcode-servidor.log"
        registrado.write_text("uno\ndos\n", encoding="utf-8")
        ruta, origen = logs_servidor.resolver(
            "mcode",
            instancias={"mcode": {"log": str(registrado)}},
            servicios=str(self.servicios),
            raices=(str(self.raiz),),
        )
        self.assertEqual(ruta, os.path.realpath(str(registrado)))
        self.assertEqual(origen, "instancia")

    def test_rechaza_ruta_arbitraria_del_registro(self):
        for arbitraria in (
            "/etc/hosts",
            "/tmp/otro.log",
            str(self.raiz / ".." / "fuera.log"),
        ):
            with self.assertRaises(logs_servidor.ServidorDesconocido):
                logs_servidor.resolver(
                    "foraneo",
                    instancias={"foraneo": {"log": arbitraria}},
                    servicios=str(self.servicios),
                    raices=(str(self.raiz),),
                )

    def test_rechaza_enlace_que_sale_de_la_raiz(self):
        fuera = self.raiz.parent / "fuera-g5.log"
        fuera.write_text("secreto\ndatos\n", encoding="utf-8")
        self.addCleanup(fuera.unlink, missing_ok=True)
        enlace = self.raiz / "mcode-servidor.log"
        enlace.symlink_to(fuera)
        with self.assertRaises(logs_servidor.ServidorDesconocido):
            logs_servidor.resolver(
                "enlazado",
                instancias={"enlazado": {"log": str(enlace)}},
                servicios=str(self.servicios),
                raices=(str(self.raiz),),
            )

    def test_leer_tambien_confina_la_ruta(self):
        with self.assertRaises(logs_servidor.ServidorDesconocido):
            logs_servidor.leer(
                "foraneo",
                10,
                instancias={"foraneo": {"log": "/etc/hosts"}},
                servicios=str(self.servicios),
                raices=(str(self.raiz),),
            )


class TestTruncadoRonda2(unittest.TestCase):
    """Tope de tamaño y menos líneas pedidas son cosas distintas."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.servicios = Path(self.tmp.name) / "servicios"
        self.servicios.mkdir()
        self.raices = (str(self.servicios),)

    def test_menos_lineas_pedidas_no_es_limite_de_tamano(self):
        (self.servicios / "corto.log").write_text(
            "\n".join(f"linea {i}" for i in range(20)), encoding="utf-8"
        )
        salida = logs_servidor.leer(
            "corto", 5, servicios=str(self.servicios), raices=self.raices
        )
        self.assertEqual(salida["estado"], "ok")
        self.assertFalse(salida["por_tamano"])
        self.assertEqual(salida["lineas_omitidas"], 15)
        self.assertTrue(salida["truncado"])

    def test_limite_de_tamano_se_marca_aparte(self):
        (self.servicios / "largo.log").write_bytes(
            b"x" * (logs_servidor.MAX_BYTES + 4096)
        )
        salida = logs_servidor.leer(
            "largo", 200, servicios=str(self.servicios), raices=self.raices
        )
        self.assertTrue(salida["por_tamano"])
        self.assertLessEqual(salida["bytes_leidos"], logs_servidor.MAX_BYTES)


class TestSondeoRonda2(unittest.TestCase):
    """El sondeo de endpoints no suma timeouts en estado_app."""

    def test_sondeo_es_paralelo(self):
        catalogo = {}
        instancias = {f"inst{i}": (9000 + i, "x") for i in range(5)}

        def lento(puerto, ruta, espera):
            time.sleep(0.15)
            return {"modelo": f"modelo-{puerto}"}

        t0 = time.monotonic()
        salida = endpoints.descubrir(
            {"modelos": []},
            catalogo=catalogo,
            instancias=instancias,
            json_local=lento,
        )
        transcurrido = time.monotonic() - t0
        self.assertEqual(len(salida), 5)
        self.assertLess(transcurrido, 0.45, f"sondeo secuencial: {transcurrido:.2f}s")


if __name__ == "__main__":
    unittest.main()
