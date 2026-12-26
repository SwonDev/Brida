"""Errores de ajustes, motivos de pausa y retirada de credenciales."""

from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock

from gestor_modelos import app_api, credenciales, descargas, rutas, util


def setUpModule():
    # Incidente: pruebas sin GESTOR_PRUEBA escribieron filas falsas en el estado real de descargas. Este módulo no
    # arranca sin aislamiento: falla antes de tocar nada, sin omitirse en silencio.
    from gestor_modelos import rutas
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas; "
                           "el estado real de descargas no se toca desde las pruebas")


class TestDescargasG4b(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("prueba sin GESTOR_PRUEBA")
        os.makedirs(rutas.ESTADO, exist_ok=True)

    @staticmethod
    def _guardar(cambios):
        datos = json.dumps(cambios).encode("utf-8")
        return app_api._despachar_descargas_g4(
            ["descargas-ajustes", "--json-stdin"], io.BytesIO(datos)
        )

    def test_mirror_invalido_devuelve_el_motivo_del_backend(self):
        respuesta = self._guardar({"hf_endpoint": "http://mirror.example"})

        self.assertEqual(respuesta["version_contrato"], 1)
        self.assertEqual(respuesta["estado"], "error")
        self.assertEqual(respuesta["error"]["codigo"], "ajuste")
        self.assertIn("https://", respuesta["error"]["mensaje"])
        self.assertIn("servidor", respuesta["error"]["mensaje"])

    def test_guardia_de_llavero_devuelve_un_error_de_ajuste(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="g4b-llavero-", dir=rutas.NVME_PRUEBAS)
        try:
            with mock.patch.dict(os.environ, {"GESTOR_TMP_PRUEBAS": raiz}):
                respuesta = self._guardar(
                    {"proxy_http": "http://usuario:clave@proxy.example:8080"}
                )
        finally:
            shutil.rmtree(raiz, ignore_errors=True)

        self.assertEqual(respuesta["estado"], "error")
        self.assertEqual(respuesta["error"]["codigo"], "ajuste")
        self.assertIn("llavero", respuesta["error"]["mensaje"])
        self.assertNotIn("clave", json.dumps(respuesta, ensure_ascii=False))

    def test_guardia_de_llavero_en_lectura_no_tumba_el_resto_de_ajustes(self):
        # Si el Llavero se niega, el resto de los ajustes se sigue leyendo y la credencial
        # figura como «desconocida» (null), no como «sin credencial». El motivo queda en el log.
        registro = os.path.join(rutas.ESTADO, "descargas-prueba.log")
        with mock.patch.object(credenciales, "_proxy_en_archivo", return_value=False), \
                mock.patch.object(credenciales, "REGISTRO_GESTOR", registro), \
                mock.patch.object(credenciales, "_validar_llavero",
                                  side_effect=RuntimeError("una prueba no puede usar un llavero real")):
            respuesta = app_api._despachar_descargas_g4(
                ["descargas-ajustes", "--json"], io.BytesIO(b"")
            )
            with open(registro, encoding="utf-8") as f:
                motivo = f.read()

        self.assertEqual(respuesta["estado"], "ok")
        self.assertIsNone(respuesta["error"])
        self.assertIn("hf_endpoint", respuesta["ajustes"])
        self.assertIn("descarga_limite_mib_s", respuesta["ajustes"])
        self.assertIsNone(respuesta["ajustes"]["proxy_http_credencial"])
        self.assertIsNone(respuesta["ajustes"]["proxy_https_credencial"])
        self.assertIn("hay_proxy(http) desconocido: RuntimeError", motivo)
        self.assertNotIn("clave", motivo.lower().replace("llavero", ""))

    def test_sin_elemento_en_llavero_es_sin_credencial_y_no_desconocido(self):
        salida = subprocess.CompletedProcess(args=[], returncode=44)
        with mock.patch.object(credenciales, "_proxy_en_archivo", return_value=False), \
                mock.patch.object(credenciales, "_security", return_value=salida):
            self.assertIs(credenciales.hay_proxy("http"), False)

    def test_error_de_llavero_con_codigo_inesperado_es_desconocido(self):
        salida = subprocess.CompletedProcess(args=[], returncode=36)
        registro = os.path.join(rutas.ESTADO, "descargas-prueba-36.log")
        with mock.patch.object(credenciales, "_proxy_en_archivo", return_value=False), \
                mock.patch.object(credenciales, "REGISTRO_GESTOR", registro), \
                mock.patch.object(credenciales, "_security", return_value=salida):
            self.assertIsNone(credenciales.hay_proxy("https"))
        with open(registro, encoding="utf-8") as f:
            self.assertIn("hay_proxy(https) desconocido", f.read())

    def test_quitar_saca_de_la_lista_lo_que_ya_acabo_y_nada_mas(self):
        ahora = time.time()
        filas = [{"id": i, "estado": e, "entrada": {}, "actualizado": ahora} for i, e in (
            ("mal", "fallo"), ("bien", "hecho"), ("sigue", "descargando"), ("espera", "en cola"))]
        util.guardar_json(descargas.COLA, filas)
        quitar = lambda ident: app_api._despachar_descargas_g4(["trabajo", "quitar", ident, "--json"])  # noqa: E731
        self.assertEqual((quitar("mal")["estado"], quitar("bien")["estado"]), ("ok", "ok"))
        for ident in ("sigue", "espera", "mal", "no-existe"):
            self.assertEqual(quitar(ident)["error"]["codigo"], "estado", ident)
        self.assertEqual([t["id"] for t in descargas.cola()], ["sigue", "espera"])

    def test_la_cola_expone_el_motivo_no_pausable(self):
        fila = {
            "id": "descarga-prueba",
            "estado": "descargando",
            "entrada": {"origen": "civitai"},
            "plan": {},
        }
        # El motivo viaja traducido; la aserción fija ES exige el orden es explícito.
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}, clear=False), \
                mock.patch.object(descargas, "cola", return_value=[fila]):
            resultado = descargas.cola_contrato()

        self.assertFalse(resultado[0]["pausable"])
        self.assertEqual(
            resultado[0]["motivo_no_pausable"],
            "Civitai no admite pausar una descarga en curso",
        )

    def test_cada_descarga_dice_que_modelo_es(self):
        """Sin su nombre, el Asistente solo ve un id y cancela a ciegas."""
        for fila, nombre in (
                ({"entrada": {"origen": "hf", "repo": "org/modelo"}, "resumen": {"que": "org/modelo · GGUF"}}, "org/modelo"),
                ({"entrada": {"origen": "civitai", "version": 42}, "plan": {"nombre": "Luz de cine"}, "resumen": {"que": "42"}}, "Luz de cine"),
                ({"entrada": {"origen": "civitai", "version": 42}, "resumen": {"que": "civitai:42"}}, "civitai:42"), ({}, None)):
            with self.subTest(nombre=nombre), mock.patch.object(descargas, "cola", return_value=[{"id": "x", "estado": "en cola", **fila}]):
                self.assertEqual(descargas.cola_contrato()[0]["nombre"], nombre)

    def test_con_restos_ensena_lo_que_otras_dejaron_a_medias(self):
        from gestor_modelos import limpieza
        a_medias = [{"id": "a1", "nombre": "org/cortado", "bytes": 7, "ejecutable": True},
                    {"id": "a2", "nombre": "org/en-pausa", "bytes": 5, "ejecutable": False, "motivo_no_ejecutable": "es suyo"},
                    {"id": "a3", "nombre": "org/abierto", "bytes": 3, "ejecutable": False, "motivo_no_ejecutable": "está abierto"}]
        cola = [{"id": "d1", "estado": "descargando", "entrada": {"repo": "org/otro"}},
                {"id": "d2", "estado": "pausada", "entrada": {"repo": "Org/En-Pausa"}}]
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}), mock.patch.object(descargas, "cola", return_value=cola), \
                mock.patch.object(limpieza, "preparar", return_value={"elementos": a_medias}) as preparar:
            filas = descargas.con_restos()
        self.assertEqual(preparar.call_args.args[0]["tipos"], ["descarga_a_medias"])
        self.assertEqual([(f["id"], f["estado"]) for f in filas],
                         [("d1", "descargando"), ("d2", "pausada"), ("a1", "a medias"), ("a3", "a medias")])
        self.assertIn("limpieza_hacer", filas[2]["mensaje"])
        self.assertEqual(filas[3]["mensaje"], "está abierto")

    def test_quitar_credencial_actualiza_ajustes_y_no_devuelve_el_secreto(self):
        guardado = self._guardar(
            {"proxy_http": "http://usuario-prueba:clave-prueba@proxy.example:8080"}
        )
        self.assertEqual(guardado["estado"], "ok")
        self.assertIsNone(guardado["error"])
        self.assertEqual(guardado["ajustes"]["proxy_http"], "http://proxy.example:8080")
        self.assertTrue(guardado["ajustes"]["proxy_http_credencial"])
        self.assertNotIn("usuario-prueba", json.dumps(guardado, ensure_ascii=False))
        self.assertNotIn("clave-prueba", json.dumps(guardado, ensure_ascii=False))

        quitado = self._guardar({"proxy_http": ""})
        self.assertEqual(quitado["estado"], "ok")
        self.assertIsNone(quitado["error"])
        self.assertFalse(quitado["ajustes"]["proxy_http_credencial"])


if __name__ == "__main__":
    unittest.main()
