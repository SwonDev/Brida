"""Contrato del Centro de salud en el CLI.

Tres formas `salud estado|comprobar|exportar --json-stdin`, con sobre versionado y estricto, respuesta siempre
estable y errores tipados. Consume `centro_salud` sin recalcular pesos aquí.

Se prueba por las dos puertas reales: `app_api.despachar` (lo que usa la app) y el CLI del borrador con HOME y
estado aislados (lo que usa una persona o un script). Nada sale a la red ni toca el estado real.
"""
from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import app_api, app_api_servicios_estado, rutas

LIB = Path(__file__).resolve().parents[2]
CONTROL = LIB / "bin" / "modelos-control"


def _entorno_aislado(tmp: str) -> dict:
    """Entorno del CLI con HOME y estado dentro de `tmp`, sin variables GESTOR_/BRIDA_ heredadas del proceso de pruebas."""
    casa = os.path.join(tmp, "casa")
    os.makedirs(casa, exist_ok=True)
    entorno = {k: v for k, v in os.environ.items() if not k.startswith(("GESTOR_", "BRIDA_"))}
    entorno.update(HOME=casa, BRIDA_TMP=tmp, PYTHONDONTWRITEBYTECODE="1", GESTOR_LIB=str(LIB), PYTHONPATH=str(LIB))
    return entorno


def despachar(argv, cuerpo="{}"):
    return app_api.despachar(list(argv), io.StringIO(cuerpo))


class SobreYFormasTests(unittest.TestCase):
    """Las tres formas, la versión y los campos: el contrato que la app consume."""

    def test_las_tres_formas_estan_en_la_tabla_y_la_ayuda(self):
        import importlib.util
        from importlib.machinery import SourceFileLoader

        _cargador = SourceFileLoader("modelos_control_salud", str(CONTROL))
        cli = importlib.util.module_from_spec(
            importlib.util.spec_from_loader("modelos_control_salud", _cargador))
        _cargador.exec_module(cli)
        formas = [" ".join(forma) for forma, _ in cli.ORDENES_APP]
        for esperada in ("salud estado --json-stdin", "salud comprobar --json-stdin", "salud exportar --json-stdin"):
            self.assertIn(esperada, formas)
            self.assertIn(esperada, cli.AYUDA_ORDENES_APP, "la ayuda se genera de la tabla única")

    def test_estado_sin_revision_es_parcial_y_no_inventa_salud(self):
        with mock.patch.object(app_api_servicios_estado, "_salud_estado_actual", lambda: {
                "version_contrato": 1, "estado": "parcial", "error": None, "capturado": "2026-12-07T19:00:00Z",
                "proxima_comprobacion": "2026-12-07T19:15:00Z", "puntuacion": None, "cobertura": 0.0,
                "comprobaciones": []}):
            salida = despachar(["salud", "estado", "--json-stdin"], '{"version_contrato": 1}')
        self.assertEqual(salida["version_contrato"], 1)
        self.assertEqual(salida["estado"], "parcial")
        self.assertIsNone(salida["error"])
        self.assertIsNone(salida["puntuacion"], "sin comprobaciones no hay puntuación que inventar")
        self.assertEqual(salida["cobertura"], 0.0)

    def test_version_futura_falla_con_codigo_tipado(self):
        salida = despachar(["salud", "estado", "--json-stdin"], '{"version_contrato": 2}')
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "version")
        self.assertEqual(salida["version_contrato"], 1, "el error también habla la versión que el backend entiende")

    def test_version_ausente_o_booleana_no_vale(self):
        for cuerpo in ('{}', '{"version_contrato": true}', '{"version_contrato": "1"}',
                       '{"version_contrato": 1.0}'):
            with self.subTest(cuerpo=cuerpo):
                salida = despachar(["salud", "estado", "--json-stdin"], cuerpo)
                self.assertEqual(salida["error"]["codigo"], "version")

    def test_clave_extra_falla_en_las_tres_formas(self):
        for forma in ("estado", "comprobar", "exportar"):
            with self.subTest(forma=forma):
                salida = despachar(["salud", forma, "--json-stdin"],
                                   '{"version_contrato": 1, "ruta": "/ruta-prueba/Otro"}')
                self.assertEqual(salida["error"]["codigo"], "entrada")
                self.assertIn("ruta", salida["error"]["mensaje"], "el mensaje dice qué sobra")

    def test_forzar_solo_en_comprobar_y_solo_booleano(self):
        salida = despachar(["salud", "estado", "--json-stdin"], '{"version_contrato": 1, "forzar": true}')
        self.assertEqual(salida["error"]["codigo"], "entrada")
        salida = despachar(["salud", "comprobar", "--json-stdin"],
                           '{"version_contrato": 1, "forzar": "si"}')
        self.assertEqual(salida["error"]["codigo"], "entrada")
        with mock.patch.object(app_api_servicios_estado, "_salud_estado_actual", lambda: {
                "version_contrato": 1, "estado": "ok", "error": None, "capturado": "2026-12-07T19:00:00Z",
                "proxima_comprobacion": "2026-12-07T19:15:00Z", "puntuacion": 86, "cobertura": 1.0,
                "comprobaciones": []}), \
                mock.patch.object(app_api_servicios_estado, "_salud_pedir_al_vigilante", return_value={"adelantada": True}):
            salida = despachar(["salud", "comprobar", "--json-stdin"],
                               '{"version_contrato": 1, "forzar": true}')
        self.assertEqual(salida["estado"], "ok")
        self.assertTrue(salida["forzado"])

    def _comprobar(self, respuesta, *, forzar=True, proxima="2026-12-07T19:15:00Z"):
        """`salud comprobar` con un vigilante de mentira que, si la hace, deja una instantánea nueva."""
        guardada = {"version_contrato": 1, "estado": "ok", "error": None, "capturado": "2026-12-07T19:00:00Z",
                    "proxima_comprobacion": proxima, "puntuacion": 90, "cobertura": 1.0, "comprobaciones": []}

        def vigilante():
            if respuesta.get("adelantada"):
                guardada.update(capturado="2026-12-07T19:05:00Z", puntuacion=70)
            return respuesta

        with mock.patch.object(app_api_servicios_estado, "_salud_estado_actual", side_effect=lambda: dict(guardada)), \
                mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}), \
                mock.patch.object(app_api_servicios_estado, "_salud_pedir_al_vigilante", side_effect=vigilante) as pedir:
            cuerpo = json.dumps({"version_contrato": 1, "forzar": forzar})
            return despachar(["salud", "comprobar", "--json-stdin"], cuerpo), pedir.call_count

    def test_comprobar_hace_la_revision_y_devuelve_la_fecha_nueva(self):
        salida, _ = self._comprobar({"adelantada": True})
        self.assertEqual((salida["adelantada"], salida["aplazada"], salida["capturado"], salida["puntuacion"]),
                         (True, None, "2026-12-07T19:05:00Z", 70))

    def test_comprobar_dice_por_que_no_y_cuando(self):
        for respuesta, codigo, fragmentos in (
                ({"adelantada": False, "codigo": "modelo_trabajando"}, "modelo_trabajando", ("trabajando", "en cuanto termine")),
                ({"adelantada": False, "codigo": "volumen", "causa": "Datos no está conectado."}, "volumen",
                 ("Datos no está conectado.", "cuando vuelva")),
                ({"adelantada": False, "codigo": "otra cosa"}, "sin_resultado", ("próxima revisión",)),
                ({}, "sin_resultado", ("próxima revisión",))):
            with self.subTest(respuesta):
                salida, _ = self._comprobar(respuesta)
                self.assertEqual((salida["adelantada"], salida["aplazada"]["codigo"], salida["puntuacion"]),
                                 (False, codigo, 90))
                for fragmento in fragmentos:
                    self.assertIn(fragmento, salida["aplazada"]["mensaje"])

    def test_sin_forzar_una_revision_vigente_no_se_repite(self):
        salida, pedidas = self._comprobar({"adelantada": True}, forzar=False, proxima="2999-01-01T00:00:00Z")
        self.assertEqual((salida["adelantada"], salida["aplazada"], pedidas), (False, None, 0))
        self.assertEqual(self._comprobar({"adelantada": True}, forzar=False)[1], 1)

    def test_cada_motivo_del_vigilante_tiene_su_texto_en_los_tres_idiomas(self):
        from gestor_modelos import idioma
        for codigo in app_api.SALUD_APLAZADA:
            for lengua in ("es", "en", "zh-Hans"):
                self.assertTrue(idioma.texto(f"salud_aplazada_{codigo}", codigo=lengua, causa="x"))

    def test_entrada_rota_no_revienta_y_responde_json_estable(self):
        for cuerpo in ("", "no-json", "[1, 2]", "{a: 1}", "\x00"):
            with self.subTest(cuerpo=cuerpo):
                salida = despachar(["salud", "estado", "--json-stdin"], cuerpo)
                self.assertEqual(salida["version_contrato"], 1)
                self.assertEqual(salida["estado"], "error")
                self.assertIn("codigo", salida["error"])

    def test_entrada_demasiado_grande_se_rechaza_antes_de_parsear(self):
        cuerpo = '{"version_contrato": 1, "relleno": "' + "x" * (app_api.SALUD_MAX_STDIN + 10) + '"}'
        salida = despachar(["salud", "estado", "--json-stdin"], cuerpo)
        self.assertEqual(salida["error"]["codigo"], "entrada")

    def test_forma_no_admitida_da_error_de_orden(self):
        for argv in (["salud"], ["salud", "estado"], ["salud", "borrar", "--json-stdin"],
                     ["salud", "estado", "--json"]):
            with self.subTest(argv=argv):
                salida = app_api.despachar(argv)
                self.assertEqual(salida["error"]["codigo"], "orden")

    def test_una_orden_ajena_sigue_siendo_none(self):
        self.assertIsNone(app_api._despachar_salud(["estado-app", "--json"]))


class InstantaneaRealTests(unittest.TestCase):
    """La instantánea vigente sale del estado, sin inventar y sin romperse con un archivo raro."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="salud-b3-", dir=os.environ.get("GESTOR_PRUEBA") or None)
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def _estado(self, contenido) -> str:
        ruta = os.path.join(self.tmp, "salud.json")
        if contenido is not None:
            with open(ruta, "w", encoding="utf-8") as archivo:
                archivo.write(contenido if isinstance(contenido, str) else json.dumps(contenido))
        return ruta

    def test_lee_la_instantanea_del_vigilante_tal_cual(self):
        instantanea = {"version_contrato": 1, "estado": "aviso", "error": None,
                       "capturado": "2026-12-07T19:00:00Z", "proxima_comprobacion": "2026-12-07T19:15:00Z",
                       "puntuacion": 86, "cobertura": 0.94,
                       "comprobaciones": [{"id": "raiz:modelos", "categoria": "almacenamiento", "estado": "aviso",
                                           "peso": 25, "causa": {"codigo": "volumen_inaccesible"}, "reparable": False}]}
        with mock.patch.object(rutas, "estado", return_value=self._estado(instantanea)):
            salida = despachar(["salud", "estado", "--json-stdin"], '{"version_contrato": 1}')
        self.assertEqual(salida, instantanea)

    def test_un_archivo_ilegible_o_de_otro_contrato_es_parcial(self):
        for contenido in ("{", "[]", '{"version_contrato": 2, "comprobaciones": []}',
                          '{"version_contrato": 1, "comprobaciones": "no"}', None):
            with self.subTest(contenido=contenido):
                ruta = self._estado(contenido)
                with mock.patch.object(rutas, "estado", return_value=ruta):
                    salida = despachar(["salud", "estado", "--json-stdin"], '{"version_contrato": 1}')
                self.assertEqual(salida["estado"], "parcial")
                self.assertIsNone(salida["puntuacion"])
                self.assertEqual(salida["comprobaciones"], [])

    def test_exportar_no_filtra_rutas_ni_datos_privados(self):
        from gestor_modelos import centro_salud

        comprobaciones = [centro_salud.comprobacion(
            id="raiz:modelos", categoria="almacenamiento", estado="critico", peso=25,
            causa={"codigo": "volumen_inaccesible", "resumen": "El volumen de prueba no responde"}, reparable=True)]
        instantanea = centro_salud.instantanea(comprobaciones, capturado="2026-12-07T19:00:00Z",
                                               proxima_comprobacion="2026-12-07T19:15:00Z")
        with mock.patch.object(rutas, "estado", return_value=self._estado(instantanea)):
            texto = despachar(["salud", "exportar", "--json-stdin"], '{"version_contrato": 1}')
        self.assertIsInstance(texto, str, "exportar devuelve el documento serializado por el exportador")
        for prohibido in ("/ruta-prueba", "volumen de prueba"):
            self.assertNotIn(prohibido, texto, "la exportación no saca rutas ni texto libre")
        comprobacion = json.loads(texto)["comprobaciones"][0]
        self.assertEqual(comprobacion["causa"], {"codigo": "volumen_inaccesible", "resumen": "El almacenamiento no responde."})
        self.assertIs(comprobacion["reparable"], True)


class ErrorDeB4Tests(unittest.TestCase):
    """Si `diagnostico_exportable` rechaza la instantánea, `exportar` responde el sobre de error habitual,
    sin eco del dato crudo."""

    def test_error_de_b4_sale_como_sobre_de_error_sin_eco(self):
        from gestor_modelos import diagnostico_exportable

        crudo = "/ruta-prueba/secreto"
        with mock.patch.object(diagnostico_exportable, "exportar", side_effect=diagnostico_exportable.ErrorExportacion(
                "fuga_detectada", f"el informe contenía {crudo}")):
            salida = despachar(["salud", "exportar", "--json-stdin"], '{"version_contrato": 1}')
        self.assertEqual(salida["version_contrato"], 1)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "fuga_detectada")
        self.assertNotIn(crudo, json.dumps(salida), "el mensaje del exportador no se repite: el dato crudo nunca sale")


class CuadreConAppTests(unittest.TestCase):
    """Cuadre con la app: lo que emite `salud exportar` por el CLI lo decodifica `DocumentoSaludExportable`.

    La instantánea es sintética y se construye con la API real de `centro_salud`. El estado se escribe en la ruta que
    resuelve el propio CLI, que debe caer dentro del temporal. Las claves y tipos son los que lee
    `BackendCliente+Salud.swift`.
    """

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="salud-b3-cuadre-", dir=os.environ.get("GESTOR_PRUEBA") or None)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.entorno = _entorno_aislado(self.tmp)

    def _escribir_instantanea(self):
        from gestor_modelos import centro_salud

        comprobaciones = [
            centro_salud.comprobacion(id="raiz:modelos", categoria="almacenamiento", estado="critico", peso=25,
                                      causa={"codigo": "volumen_inaccesible", "resumen": "El volumen de prueba no responde"},
                                      reparable=True),
            centro_salud.comprobacion(id="servicio:datos", categoria="espacio", estado="aviso", peso=20,
                                      causa={"codigo": "espacio_bajo", "resumen": "Quedan 3 GB en el volumen de prueba"}),
            centro_salud.comprobacion(id="backend:contrato", categoria="backend", estado="aviso", peso=15,
                                      causa={"codigo": "fallo_no_catalogado", "resumen": "texto libre del backend"}),
            centro_salud.comprobacion(id="modelos:modelos", categoria="modelos", estado="correcto", peso=10),
        ]
        instantanea = centro_salud.instantanea(comprobaciones, capturado="2026-12-08T10:00:00Z",
                                               proxima_comprobacion="2026-12-08T10:15:00Z")
        proceso = subprocess.run([sys.executable, "-c", "from gestor_modelos import rutas; print(rutas.estado('salud.json'))"],
                                 capture_output=True, text=True, timeout=120, env=self.entorno, cwd=str(LIB))
        ruta = os.path.realpath(proceso.stdout.strip())
        self.assertTrue(ruta.startswith(os.path.realpath(self.tmp) + os.sep), f"el estado no cae en el temporal: {ruta}")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "w", encoding="utf-8") as archivo:
            json.dump(instantanea, archivo, ensure_ascii=False)

    def test_el_documento_del_cli_tiene_las_claves_y_tipos_que_decodifica_la_app(self):
        self._escribir_instantanea()
        proceso = subprocess.run([sys.executable, str(CONTROL), "salud", "exportar", "--json-stdin"],
                                 input='{"version_contrato": 1}', capture_output=True, text=True, timeout=120,
                                 env=self.entorno)
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        texto = proceso.stdout
        # Bytes tal cual: el CLI no vuelve a serializar lo que `diagnostico_exportable` saneó (formato de
        # `diagnostico_exportable`: indent=1, UTF-8, salto final).
        self.assertEqual(texto, json.dumps(json.loads(texto), ensure_ascii=False, indent=1) + "\n")
        documento = json.loads(texto)

        self.assertEqual(documento["tipo"], "diagnostico_salud")
        self.assertIs(type(documento["version_contrato"]), int)
        self.assertEqual(documento["version_contrato"], 1)
        self.assertIsNone(documento["error"])
        self.assertIsInstance(documento["generado"], str)
        self.assertIs(type(documento["truncado"]), bool)
        self.assertIsInstance(documento["omitidos"], list)
        for omision in documento["omitidos"]:
            self.assertEqual(set(omision), {"campo", "razon"})
            self.assertTrue(all(isinstance(omision[k], str) for k in ("campo", "razon")))

        resumen = documento["resumen"]
        self.assertIsInstance(resumen["estado"], str)
        for clave in ("puntuacion", "cobertura"):  # Swift los decodifica como Int? y Double?: ni bool ni texto
            valor = resumen.get(clave)
            if valor is not None:
                self.assertTrue(isinstance(valor, (int, float)) and not isinstance(valor, bool), clave)

        codigos = set()
        for comprobacion in documento["comprobaciones"]:
            self.assertTrue(all(isinstance(comprobacion[k], str) for k in ("id", "categoria", "estado")))
            peso = comprobacion.get("peso")
            self.assertTrue(peso is None or (isinstance(peso, (int, float)) and not isinstance(peso, bool)))
            self.assertIn(comprobacion.get("reparable", False), (True, False))
            causa = comprobacion.get("causa")
            if causa is not None:
                self.assertEqual(set(causa), {"codigo", "resumen"}, "CausaSalud es estricta: solo codigo y resumen")
                self.assertTrue(all(isinstance(causa[k], str) for k in ("codigo", "resumen")))
                codigos.add(causa["codigo"])
        self.assertIn("volumen_inaccesible", codigos, "al menos una causa del catálogo")
        self.assertIn("otro", codigos, "al menos una causa fuera del catálogo")
        self.assertNotIn("volumen de prueba", texto)
        self.assertNotIn("/ruta-prueba", texto)


class PorCliTests(unittest.TestCase):
    """Punta a punta por el CLI del borrador, con HOME y estado aislados."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="salud-b3-cli-", dir=os.environ.get("GESTOR_PRUEBA") or None)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.estado = os.path.join(self.tmp, "estado")
        os.makedirs(self.estado)
        self.entorno = _entorno_aislado(self.tmp)

    def correr(self, forma: str, cuerpo: str):
        proceso = subprocess.run([sys.executable, str(CONTROL), "salud", forma, "--json-stdin"],
                                 input=cuerpo, capture_output=True, text=True, timeout=120, env=self.entorno)
        return proceso.returncode, json.loads(proceso.stdout)

    def test_las_tres_formas_por_el_cli(self):
        codigo, salida = self.correr("estado", '{"version_contrato": 1}')
        self.assertEqual(codigo, 0)
        self.assertEqual(salida["version_contrato"], 1)
        self.assertIsNone(salida["error"])
        self.assertIn("puntuacion", salida)

        codigo, salida = self.correr("comprobar", '{"version_contrato": 1, "forzar": true}')
        self.assertEqual(codigo, 0)
        self.assertTrue(salida["forzado"])

        codigo, salida = self.correr("exportar", '{"version_contrato": 1}')
        self.assertEqual(codigo, 0)
        self.assertEqual(salida["tipo"], "diagnostico_salud")

    def test_error_tipado_sale_con_codigo_no_cero_y_json_estable(self):
        for forma, cuerpo, codigo_error in (
                ("estado", '{"version_contrato": 7}', "version"),
                ("estado", '{"version_contrato": 1, "sobra": 1}', "entrada"),
                ("comprobar", '{"version_contrato": 1, "forzar": 1}', "entrada"),
                ("estado", "roto", "entrada")):
            with self.subTest(forma=forma, cuerpo=cuerpo):
                codigo, salida = self.correr(forma, cuerpo)
                self.assertNotEqual(codigo, 0)
                self.assertEqual(salida["version_contrato"], 1)
                self.assertEqual(salida["error"]["codigo"], codigo_error)
                self.assertTrue(salida["error"]["mensaje"])


if __name__ == "__main__":
    unittest.main()
