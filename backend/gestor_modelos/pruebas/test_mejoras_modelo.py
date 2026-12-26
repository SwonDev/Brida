"""Activar y quitar la visión o el borrador de un modelo: se prueba antes, se mide y se vuelve atrás. En un subproceso
aislado; el Hub, la cola y las pruebas de motor son dobles: ni red, ni descargas, ni modelos cargados."""
from __future__ import annotations

import io
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import types
import unittest
from contextlib import nullcontext
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import borrado_temporales, firmas, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave, entorno  # noqa: E402

A, B = "a" * 40, "b" * 40
REPO = "org/Modelo-GGUF"
SHA = "1" * 64


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_mejoras_modelo", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env=entorno.entorno_aislado(
                               sandbox=borrado_temporales.sandbox_fresca(self, "gestor-mejoras-", rutas.NVME_PRUEBAS),
                               GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"))
        self.assertEqual(r.returncode, 0, r.stdout[-2500:] + r.stderr[-4000:])
        hechas = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        self.assertGreater(int(hechas[1]) if hechas else 0, 1, r.stderr[-2000:])
        print(f"INTERNO: Ran {hechas[1]} tests")


class Cola:
    def __init__(self):
        self.filas, self.lanzados = [], 0

    def encolar(self, entrada, resumen=None):
        self.filas.append({"id": f"cola{len(self.filas)}", "entrada": entrada, "resumen": resumen, "estado": "en cola",
                           "mensaje": "en cola"})
        return dict(self.filas[-1])

    def cola(self):
        return [dict(f) for f in self.filas]

    def lanzar_trabajador(self):
        self.lanzados += 1

    def cancelar(self, tid):
        next(f for f in self.filas if f["id"] == tid)["estado"] = "cancelado"


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMejoras(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import actualizaciones, alta, descargas, estado_sistema, mejoras_modelo, trabajos, util
        self.assertTrue(rutas.aislado())
        self.mm, self.alta, self.util, self.tm, self.descargas = mejoras_modelo, alta, util, trabajos, descargas
        firma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, firma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(firma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        self.hub = borrado_temporales.sandbox_fresca(self, "hub-", rutas.NVME_PRUEBAS)
        self.snap = f"{self.hub}/models--org--Modelo-GGUF/snapshots/{A}"
        os.makedirs(self.snap)
        self.pesos = self._gguf("modelo-Q4_K_M.gguf", "qwen3")
        for ruta in (rutas.OVERRIDES, rutas.CATALOGO, actualizaciones.CACHE, alta.PENDIENTES, mejoras_modelo._ruta()):
            if os.path.exists(ruta):
                os.remove(ruta)
        shutil.rmtree(rutas.estado("trabajos"), ignore_errors=True)
        util.guardar_json(descargas.COLA, [])
        self.over = {"m": {
            "contexto": 8192, "motor": "llamacpp", "motor_elegido": "llamacpp", "pesos": self.pesos,
            "motores": {"llamacpp": {"motor": "llamacpp", "pesos": self.pesos, "n_gpu_layers": 999}},
            "origen_descarga": {"fuente": "huggingface", "repo": REPO, "commit": A, "archivos": ["modelo-Q4_K_M.gguf"]}}}
        self._ajustes(self.over)
        util.guardar_json(actualizaciones.CACHE, {"local": {"m": {"mejoras": [
            {"clase": "vision", "archivo": "mmproj-F16.gguf", "bytes": 900}]}}})
        self.probadas, self.ordenes = [], []
        self.resultados = [("ok", "", 40.0), ("ok", "", 72.5)]
        self.libre, self.cargado, self.otra_prueba, self.durante = True, {}, None, {}

        def probar(spec, ident):
            self.probadas.append(spec)
            self.durante.pop(len(self.probadas), lambda: None)()   # lo que hace la persona mientras corre esa prueba
            return self.resultados.pop(0)
        prueba = types.SimpleNamespace(
            turno=lambda: nullcontext(self.otra_prueba), probar_spec=probar,
            nadie_trabajando=lambda: (self.libre, "hay modelos respondiendo"))
        for parche in (mock.patch.object(rutas, "HF_HUB", self.hub), mock.patch.dict(sys.modules, {"motores_prueba": prueba}),
                       mock.patch.object(mejoras_modelo, "_control", lambda *a: self.ordenes.append(a)),
                       mock.patch.object(mejoras_modelo, "_cargado", lambda ident: self.cargado),
                       mock.patch.object(estado_sistema, "_catalogo", lambda: util.leer_json(rutas.CATALOGO, {}))):
            parche.start()
            self.addCleanup(parche.stop)

    def _gguf(self, nombre, arquitectura, carpeta=None):
        """Un GGUF de verdad, solo con su cabecera."""
        ruta = os.path.join(carpeta or self.snap, nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        clave, valor = b"general.architecture", arquitectura.encode()
        with open(ruta, "wb") as f:
            f.write(b"GGUF" + struct.pack("<IQQQ", 3, 0, 1, len(clave)) + clave + struct.pack("<IQ", 8, len(valor)) + valor)
        return ruta

    def _ajustes(self, ajustes):
        self.util.guardar_json(rutas.OVERRIDES, ajustes)
        self.alta.publicar()

    def ajustes(self):
        return self.util.leer_json(rutas.OVERRIDES, {})

    def catalogo(self):
        return self.util.leer_json(rutas.CATALOGO, {})["m"]

    def pedir(self, clase, activar=True, *, cola=None, huella=None, info=None, **mas):
        """Lo que hace la app: preparar, firmar lo que se enseñó y ejecutar el trabajo."""
        datos = {"version_contrato": 1, "modelo_id": "m", "clase": clase, "activar": activar, **mas}
        sal = self.mm.ejecutar(datos, info_hf=info)
        if sal["estado"] != "preparado":
            return sal
        conf = _firma_clave.confirmacion(firmas, self.clave, "mejora_modelo.cambiar",
                                         huella or sal["confirmacion"]["huella"])
        cola = cola or Cola()
        sal = self.mm.ejecutar({**datos, "confirmacion": conf}, info_hf=info, descargas_mod=cola,
                               lanzar=self.mm.ejecutar_trabajo)
        return self.mm.estado(sal["job_id"], descargas_mod=cola) if sal.get("job_id") else sal

    # ── Lo que ya está en el disco ──
    def test_un_borrador_del_disco_se_activa_medido_y_llega_al_arranque(self):
        borrador = self._gguf("dflash-modelo.gguf", "dflash2")
        sal = self.pedir("borrador")
        self.assertEqual((sal["estado"], sal["error"], sal["bytes_a_descargar"]), ("completado", None, 0))
        # Primero como estaba y luego con la pieza: lo único que cambia entre las dos medidas.
        antes, ahora = self.probadas
        self.assertNotIn("draft_gguf", antes)
        self.assertEqual({k: v for k, v in ahora.items() if k not in antes},
                         {"draft_gguf": borrador, "spec_type": "draft-dflash2"})
        # El catálogo que leen los servidores, regenerado de verdad.
        self.assertEqual((self.catalogo()["draft_gguf"], self.catalogo()["spec_type"]), (borrador, "draft-dflash2"))
        fila = self.mm.activada("m", self.catalogo(), "borrador")
        self.assertEqual((fila["antes_tok_s"], fila["ahora_tok_s"]), (40.0, 72.5))

    def test_quitar_deja_los_ajustes_como_estaban_y_volver_a_activar_no_baja_nada(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        self.pedir("borrador")
        self.assertIn("dflash-modelo.gguf", self.ajustes()["m"]["origen_descarga"]["archivos"])
        sal = self.pedir("borrador", False)
        self.assertEqual((sal["estado"], self.ajustes()), ("completado", self.over))
        self.assertNotIn("draft_gguf", self.catalogo())
        self.assertIsNone(self.mm.activada("m", self.catalogo(), "borrador"))
        otra = self.mm.preparar({"version_contrato": 1, "modelo_id": "m", "clase": "borrador", "activar": True,
                                 "solo_en_disco": True})
        self.assertEqual((otra["estado"], otra["bytes_a_descargar"]), ("preparado", 0))
        self.assertEqual(self.pedir("borrador", False)["error"]["codigo"], "no_activa")

    def test_un_modelo_encontrado_en_el_disco_vuelve_a_quedar_sin_ajustes(self):
        otra = borrado_temporales.sandbox_fresca(self, "sueltos-", rutas.NVME_PRUEBAS)
        pesos, borrador = self._gguf("s.gguf", "qwen3", otra), self._gguf("draft-s.gguf", "qwen3", otra)
        self._ajustes({})
        self.util.guardar_json(rutas.CATALOGO, {"m": {"motor": "llamacpp", "pesos": pesos, "origen": "escaneo",
                                                      "borradores_disponibles": [borrador]}})
        with mock.patch.object(self.mm, "_sincronizar", lambda: self.util.guardar_json(
                rutas.CATALOGO, {"m": {"motor": "llamacpp", "pesos": pesos, **self.ajustes().get("m", {})}})):
            self.pedir("borrador")
            # Un modelo pequeño corriente también sirve de borrador.
            self.assertEqual(self.ajustes(), {"m": {"draft_gguf": borrador, "spec_type": "draft-simple"}})
            self.pedir("borrador", False)
        self.assertEqual(self.ajustes(), {})

    def test_si_con_la_pieza_no_funciona_no_se_toca_nada(self):
        self._gguf("mtp-modelo.gguf", "qwen3-mtp")
        self.resultados = [("ok", "", 40.0), ("fallo", "el servidor salió con 1", None)]
        sal = self.pedir("borrador")
        self.assertEqual((sal["estado"], sal["error"]["codigo"], self.ajustes()), ("fallido", "mejora", self.over))
        self.assertIsNone(self.mm.activada("m", self.catalogo(), "borrador"))

    def test_sin_poder_medir_como_estaba_se_activa_y_queda_sin_medir(self):
        self._gguf("mtp-modelo.gguf", "qwen3-mtp")
        self.resultados = [("fallo", "", None), ("ok", "", 30.0)]
        self.pedir("borrador")
        fila = self.mm.activada("m", self.catalogo(), "borrador")
        self.assertEqual((fila["antes_tok_s"], fila["ahora_tok_s"]), (None, 30.0))

    # ── Sin molestar a lo que se está usando ──
    def test_con_modelos_respondiendo_espera_sin_apagar_ninguno_y_se_activa_despues(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        self.libre, self.cargado = False, {"id": "m", "activo": True}
        sal = self.pedir("borrador")
        self.assertEqual((sal["estado"], bool(sal["aplazado"]), self.ordenes, self.probadas), ("completado", True, [], []))
        self.assertTrue(self.mm.en_espera("m", "borrador"))
        self.assertEqual(self.pedir("vision", info=self.hub_con("mmproj-F16.gguf"))["error"]["codigo"], "ocupado")
        self.libre = True
        resultado, = self.alta.reintentar_pendientes()
        self.assertEqual((resultado["estado"], self.mm.en_espera("m", "borrador")), ("ok", False))
        self.assertIn("draft_gguf", self.catalogo())
        self.assertEqual(self.ordenes, [("descargar", "m"), ("cargar", "m")])

    def test_lo_que_espera_se_puede_cancelar(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        self.libre = False
        self.pedir("borrador")
        self.assertEqual(self.pedir("borrador", False)["estado"], "completado")
        self.assertEqual((self.mm.en_espera("m", "borrador"), self.ajustes()), (False, self.over))

    def test_un_modelo_cargado_vuelve_a_cargarse_aunque_la_prueba_falle(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        self.cargado, self.resultados = {"id": "m", "activo": True}, [("ok", "", 40.0), ("fallo", "", None)]
        self.pedir("borrador")
        self.assertEqual(self.ordenes, [("descargar", "m"), ("cargar", "m")])

    def test_el_proceso_que_lanza_la_app_arranca_y_sabe_esperar(self):
        """El de verdad, sin ningún doble dentro: solo se le dice que hay un modelo respondiendo."""
        borrador, ordenes = self._gguf("dflash-modelo.gguf", "dflash"), tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, ordenes, True)
        control = Path(ordenes, "modelos-control")
        control.write_text('#!/bin/sh\necho \'{"sueltos": [], "modelos": [{"id": "x", "nombre": "X", "activo": true, '
                           '"trabajando": true}]}\'\n', encoding="utf-8")
        control.chmod(0o755)
        t = self.tm.registrar(self.mm.TIPO, {"modelo_id": "m", "clase": "borrador", "activar": True, "ruta": borrador})
        r = subprocess.run(rutas.orden_python("gestor_modelos.mejoras_modelo", "--job", t["id"]), capture_output=True,
                           text=True, timeout=60, env={**os.environ, "GESTOR_BIN": ordenes, "PYTHONPATH": LIB})
        fila = self.tm.leer(t["id"])
        self.assertEqual((fila["estado"], fila["meta"].get("tecnico"), r.stderr), ("completado", None, ""))
        self.assertTrue(fila["meta"]["aplazado"])
        self.assertTrue(self.mm.en_espera("m", "borrador"))

    def test_una_mejora_que_no_pasa_la_prueba_consta_en_el_historial_pero_no_como_fallo_del_modelo(self):
        from gestor_modelos import grafo, operaciones
        self._gguf("mtp-modelo.gguf", "qwen3-mtp")
        self.resultados = [("ok", "", 40.0), ("fallo", "", None)]
        self.pedir("borrador")
        entrada = next(e for e in operaciones.historial()["entradas"] if e["tipo"] == "mejora_modelo")
        self.assertEqual((entrada["objeto"], entrada["resultado"], entrada["titulo"]), ("m", "fallido", "Activar una mejora"))
        relaciones = grafo.consultar({"version_contrato": 1, "id": "modelo:m"})["relaciones"]
        self.assertEqual([r for r in relaciones if r["tipo"] == "incidencia"], [])

    def test_un_trabajo_que_murio_a_medias_no_deja_el_modelo_bloqueado(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        t = self.tm.registrar(self.mm.TIPO, {"modelo_id": "m", "clase": "borrador", "activar": True, "ruta": "x"})
        self.assertEqual(self.pedir("borrador")["error"]["codigo"], "ocupado")
        self.tm.iniciar(t["id"], pid=999_999, inicio=1)
        self.assertEqual(self.mm.estado(t["id"])["estado"], "fallido")
        self.assertEqual(self.pedir("borrador")["estado"], "completado")

    def test_no_pisa_otra_espera_del_mismo_modelo(self):
        borrador = self._gguf("dflash-modelo.gguf", "dflash")
        self.alta.guardar_pendiente("m", {"tipo": "actualizacion", "repo": REPO, "sha": B})
        self.libre = False
        self.assertEqual(self.mm.aplicar("m", "borrador", borrador)["estado"], "fallo")
        self.assertEqual(self.util.leer_json(self.alta.PENDIENTES, {})["m"]["tipo"], "actualizacion")

    # ── Lo que la persona rechaza no se activa ──
    def _en_espera(self, clase="borrador"):
        pieza = self._gguf("dflash-modelo.gguf", "dflash") if clase == "borrador" else self._gguf("mmproj-F16.gguf", "clip")
        self.libre = False
        sal = self.pedir(clase)
        self.assertTrue(self.mm.en_espera("m", clase))
        self.libre = True
        return pieza, sal["job_id"]

    def test_no_activar_mientras_se_reintenta_no_la_activa(self):
        _, jid = self._en_espera()
        dicho = []
        self.durante = {2: lambda: dicho.append(self.pedir("borrador", False))}
        resultado, = self.alta.reintentar_pendientes()
        self.assertEqual((dicho[0]["estado"], resultado["estado"]), ("completado", "cancelado"))
        self.assertEqual((self.ajustes(), self.mm.en_espera("m", "borrador")), (self.over, False))
        self.assertEqual(self.tm.leer(jid)["estado"], "cancelado")

    def test_no_activar_mientras_se_reintenta_tampoco_vuelve_a_la_espera(self):
        self._en_espera()
        self.resultados = [("ok", "", 40.0), ("aplazada", "no cabe", None)]
        self.durante = {2: lambda: self.pedir("borrador", False)}
        self.assertEqual(self.alta.reintentar_pendientes()[0]["estado"], "cancelado")
        self.assertFalse(self.mm.en_espera("m", "borrador"))

    def test_rechazada_mientras_el_vigilante_prueba_otro_modelo_ni_se_prueba(self):
        """El reparto lee la lista al empezar: lo que se rechaza después sigue en ella."""
        self._en_espera()
        fila = self.util.leer_json(self.alta.PENDIENTES, {})["m"]
        self.pedir("borrador", False)
        self.assertEqual(self.alta.reintentar("m", fila)["estado"], "cancelado")
        self.assertEqual((self.probadas, self.ajustes()), ([], self.over))

    def test_probar_los_pendientes_tambien_prueba_la_mejora(self):
        from gestor_modelos import mantenimiento_app
        _, jid = self._en_espera()
        resultado, = mantenimiento_app._reintentar_real(mantenimiento_app._pendientes_real())
        self.assertEqual((resultado["estado"], len(self.probadas)), ("ok", 2))
        self.assertTrue(self.mm.activada("m", self.catalogo(), "borrador"))
        self.assertEqual((self.tm.leer(jid)["estado"], self.tm.leer(jid)["meta"]["aplazado"]), ("completado", None))

    def test_si_al_reintentarla_no_funciona_el_historial_lo_dice(self):
        from gestor_modelos import operaciones
        self._en_espera()
        self.resultados = [("ok", "", 40.0), ("fallo", "", None)]
        self.alta.reintentar_pendientes()
        entrada = next(e for e in operaciones.historial()["entradas"] if e["tipo"] == "mejora_modelo")
        self.assertEqual(entrada["resultado"], "fallido")

    def test_al_cancelar_lo_bajado_su_descarga_deja_de_decir_que_espera(self):
        cola = Cola()
        jid = self.pedir("vision", cola=cola, info=self.hub_con("mmproj-F16.gguf"))["job_id"]
        self.util.guardar_json(self.descargas.COLA, [{**cola.filas[0], "estado": "pendiente"}])
        pieza, self.libre = self._gguf("mmproj-F16.gguf", "clip"), False
        self.mm.aplicar("m", "vision", pieza, trabajo=jid)
        self.assertEqual(self.mm.estado(jid)["estado"], "completado")
        self.pedir("vision", False)
        self.assertEqual((self.descargas.cola()[0]["estado"], self.tm.leer(jid)["estado"]), ("cancelado", "cancelado"))

    # ── Una mejora y una actualización del mismo modelo ──
    def _actualizacion(self, **mas):
        """Lo que mira quien va a cambiar el modelo: el registro y la cola."""
        if not self.tm.leer("act"):
            self.tm.registrar("actualizar_modelo", {"id": "act", "modelo_id": "m"})
            self.tm.iniciar("act", pid=os.getpid())
        self.util.guardar_json(self.descargas.COLA, [{"id": "act", "entrada": {"actualiza": "m"}, "estado": "probando",
                                                       "mensaje": "", **mas}])

    def test_con_una_actualizacion_en_marcha_no_se_activa_ni_se_quita(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        self._actualizacion()
        self.assertEqual(self.pedir("borrador")["error"]["codigo"], "ocupado")
        self._actualizacion(estado="hecho")   # el registro aún no se ha cerrado, la cola sí
        self.assertEqual(self.pedir("borrador")["estado"], "completado")
        self._actualizacion()
        self.assertEqual(self.pedir("borrador", False)["error"]["codigo"], "ocupado")
        self._actualizacion(estado="pendiente")
        self.alta.guardar_pendiente("m", {"tipo": "actualizacion", "repo": REPO, "sha": B})
        self.assertEqual(self.pedir("borrador", False)["error"]["codigo"], "ocupado")

    def test_al_confirmar_se_vuelve_a_mirar_si_hay_una_actualizacion(self):
        from gestor_modelos import actualizar_modelo
        self._gguf("dflash-modelo.gguf", "dflash")
        with mock.patch.object(actualizar_modelo, "en_marcha", mock.Mock(side_effect=[False, False, True])):
            self.assertEqual(self.pedir("borrador")["error"]["codigo"], "ocupado")
        self.assertEqual(self.tm.listar(), [])

    def test_con_una_mejora_en_marcha_o_esperando_no_se_actualiza_ni_se_vuelve_atras(self):
        from gestor_modelos import actualizar_modelo, reversibles
        listo = {"estado": "preparado", "modelo_id": "m", "de": B, "a": A, "confirmacion": {"huella": "h"}}
        lanzados = []

        def intentar():
            nueva = actualizar_modelo.ocupado_por_otro("m")
            with mock.patch.object(reversibles, "actualizacion_preparar", lambda _: dict(listo)), \
                    mock.patch.object(reversibles, "_confirmado", lambda *_: None):
                atras = reversibles.actualizacion_revertir({"version_contrato": 1, "modelo_id": "m", "confirmacion": {}},
                                                           lanzar=lanzados.append)
            return nueva, atras
        t = self.tm.registrar(self.mm.TIPO, {"modelo_id": "m", "clase": "borrador", "activar": True, "ruta": "x"})
        for _ in ("en marcha", "esperando"):
            nueva, atras = intentar()
            self.assertEqual((nueva["error"]["codigo"], atras["estado"], atras["error"]["codigo"]),
                             ("ocupado", "error", "ocupado"))
            self.tm.actualizar(t["id"], estado="completado")
            self.alta.guardar_pendiente("m", {"tipo": "mejora", "clase": "borrador", "ruta": "x"})
        self.assertEqual(lanzados, [])
        self.alta.quitar_pendiente("m")
        nueva, atras = intentar()
        self.assertEqual((nueva, atras["estado"], len(lanzados)), (None, "aceptado", 1))
        # Y volver a la versión anterior también cuenta como cambio en marcha, mientras pueda arrancar.
        self.assertTrue(actualizar_modelo.en_marcha("m"))
        with mock.patch.object(actualizar_modelo.time, "time", lambda: time.monotonic() + 1e10):
            self.assertFalse(actualizar_modelo.en_marcha("m"))

    def test_lo_que_se_reintenta_desde_descargas_tambien_cuenta_y_tambien_mira(self):
        """Una fila reintentada vuelve a la cola sin pasar por preparar ni confirmar, y su registro ya estaba cerrado."""
        from gestor_modelos import actualizar_modelo, asistente_reparacion, descargas
        self._gguf("dflash-modelo.gguf", "dflash")
        mejora = {"id": "mej", "entrada": {"mejora": {"modelo_id": "m", "clase": "vision"}}, "estado": "fallo", "mensaje": "x"}
        actualizacion = {"id": "act", "entrada": {"actualiza": "m"}, "estado": "fallo", "mensaje": "x"}
        self.tm.registrar(self.mm.TIPO, {"id": "mej", "modelo_id": "m", "clase": "vision", "activar": True, "en_cola": True})
        self.tm.actualizar("mej", estado="fallido")

        def estados():
            return [f["estado"] for f in self.descargas.cola()]
        with mock.patch.object(descargas, "lanzar_trabajador", lambda: None):
            self.util.guardar_json(self.descargas.COLA, [mejora, actualizacion])
            self.assertTrue(descargas.reintentar("mej"))
            self.assertEqual((self.mm.estado("mej")["estado"], actualizar_modelo.ocupado_por_otro("m")["error"]["codigo"]),
                             ("aceptado", "ocupado"))
            r = asistente_reparacion._accion_descargas_reintentar({"id": "act"})
            self.assertEqual((r["ok"], r["datos"], estados()), (False, {"efecto_parcial": False}, ["en cola", "fallo"]))
            self.assertIn("mejora a medias", r["detalle"])
            self.assertEqual(descargas.reintentar("act"), "")
            # Al revés, y también con una mejora que espera.
            self.util.guardar_json(self.descargas.COLA, [mejora, actualizacion])
            self.assertTrue(descargas.reintentar("act"))
            self.assertEqual((descargas.reintentar("mej"), estados()), ("", ["fallo", "en cola"]))
            self.assertEqual(self.pedir("borrador")["error"]["codigo"], "ocupado")
            self.util.guardar_json(self.descargas.COLA, [mejora, actualizacion])
            self.alta.guardar_pendiente("m", {"tipo": "mejora", "clase": "borrador", "ruta": "x"})
            self.assertEqual((descargas.reintentar("act"), estados()), ("", ["fallo", "fallo"]))

    def _version_nueva(self, *piezas):
        nuevo = self.snap.replace(A, B)
        for nombre in ("modelo-Q4_K_M.gguf", *piezas):
            self._gguf(nombre, "dflash" if nombre.startswith("dflash") else "qwen3", nuevo)
        self.resultados = [("ok", "", 80.0)]
        return nuevo

    def test_lo_que_se_cambia_durante_la_prueba_de_una_actualizacion_se_conserva(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        self.pedir("borrador")
        nuevo = self._version_nueva("dflash-modelo.gguf")
        self.durante = {3: lambda: self.mm.quitar("m", "borrador")}
        r = self.alta.actualizar("m", REPO, B, nuevo, {"archivos": ["modelo-Q4_K_M.gguf", "dflash-modelo.gguf"]})
        self.assertEqual((r["estado"], self.mm.la_usa(self.catalogo(), "borrador")), ("ok", False))
        self.assertEqual(self.catalogo()["pesos"], f"{nuevo}/modelo-Q4_K_M.gguf")

    def test_un_modelo_eliminado_durante_la_prueba_de_una_actualizacion_no_vuelve(self):
        nuevo = self._version_nueva()
        self.durante = {1: lambda: self._ajustes({})}
        r = self.alta.actualizar("m", REPO, B, nuevo, {})
        self.assertEqual((r["estado"], self.ajustes()), ("fallo", {}))

    def test_una_pieza_que_ya_no_esta_no_cuenta_como_activada(self):
        borrador = self._gguf("dflash-modelo.gguf", "dflash")
        self.pedir("borrador")
        os.remove(borrador)
        self.assertIsNone(self.mm.activada("m", self.catalogo(), "borrador"))
        # Si es su disco el que no responde, no se da por perdida.
        with mock.patch.object(self.mm, "inaccesible", lambda _: True):
            self.assertTrue(self.mm.activada("m", self.catalogo(), "borrador"))

    def test_si_la_version_nueva_no_trae_la_pieza_se_actualiza_sin_ella_y_lo_dice(self):
        from gestor_modelos import actualizar_modelo
        self._gguf("dflash-modelo.gguf", "dflash")
        self.pedir("borrador")
        m = {"instalado": {"repo": REPO, "revision": A}, "disponible": {"revision": B}}
        info = lambda *_: {"sha": B, "archivos": [{"ruta": "modelo-Q4_K_M.gguf", "tam": 9, "sha256": SHA}]}
        plan, error = actualizar_modelo._plan_hf("m", m, info)
        self.assertIsNone(error)
        self.assertEqual([x["nombre"] for x in plan["plan"]["archivos"]], ["modelo-Q4_K_M.gguf"])
        self.assertIn("dflash-modelo.gguf", plan["efectos"][0])
        nuevo = self._version_nueva()
        self.assertEqual(self.alta.actualizar("m", REPO, B, nuevo, {})["estado"], "ok")
        self.assertNotIn("draft_gguf", self.probadas[-1])
        self.assertNotIn("draft_gguf", self.catalogo())
        self.assertEqual(self.ajustes()["m"]["origen_descarga"]["archivos"], ["modelo-Q4_K_M.gguf"])
        self.assertIsNone(self.mm.activada("m", self.catalogo(), "borrador"))
        # Los pesos del modelo siguen siendo imprescindibles.
        self.assertEqual(actualizar_modelo._plan_hf("m", m, lambda *_: {"sha": B, "archivos": []})[1]["error"]["codigo"],
                         "incompatible")

    def test_al_cambiar_de_version_las_cifras_son_las_de_la_version_nueva(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        self.pedir("borrador")
        self.mm._anotar("m", "borrador", medido=1)
        nuevo = self._version_nueva("dflash-modelo.gguf")
        self.alta.actualizar("m", REPO, B, nuevo, {"archivos": ["modelo-Q4_K_M.gguf", "dflash-modelo.gguf"]})
        fila = self.mm.activada("m", self.catalogo(), "borrador")
        self.assertEqual((fila["antes_tok_s"], fila["ahora_tok_s"], fila["ruta"]), (None, 80.0, f"{nuevo}/dflash-modelo.gguf"))
        self.assertGreater(fila["medido"], 1)

    # ── Lo que se dice es lo que pasa ──
    def test_si_la_sincronizacion_no_acaba_se_dice_que_esta_activada_y_que_tardara(self):
        from gestor_modelos import desinstalar_motor, idioma
        self._gguf("dflash-modelo.gguf", "dflash")
        for fallo in ({"side_effect": subprocess.TimeoutExpired("x", 600)}, {"return_value": False}):
            with mock.patch.object(self.mm.rutas, "aislado", lambda: False), \
                    mock.patch.object(desinstalar_motor, "_sincronizar", mock.Mock(**fallo)):
                puesta = self.mm.aplicar("m", "borrador", f"{self.snap}/dflash-modelo.gguf")
                self.assertIn("draft_gguf", self.ajustes()["m"]["motores"]["llamacpp"])
                with mock.patch.object(self.mm.rutas, "aislado", lambda: True):
                    self.alta.publicar()
                quitada = self.mm.quitar("m", "borrador")
            self.assertEqual((puesta["estado"], puesta["detalle"]), ("ok", idioma.texto("mejora_activada_luego")))
            self.assertEqual((quitada["estado"], quitada["detalle"]), ("ok", idioma.texto("mejora_quitada_sin_aplicar")))
            self.assertEqual(self.ajustes(), self.over)
            self.alta.publicar()
            self.resultados = [("ok", "", 40.0), ("ok", "", 72.5)]

    def test_la_sincronizacion_dice_si_ha_acabado_bien(self):
        from gestor_modelos import desinstalar_motor
        for codigo, bien in ((0, True), (3, False)):
            with mock.patch.object(desinstalar_motor.subprocess, "run", lambda *_, **__: types.SimpleNamespace(returncode=codigo)):
                self.assertIs(desinstalar_motor._sincronizar(), bien)

    def test_sin_el_tamano_no_dice_que_ocupa_cero(self):
        sal = self.mm.preparar({"version_contrato": 1, "modelo_id": "m", "clase": "vision", "activar": True},
                               info_hf=lambda *_: {"sha": A, "archivos": [{"ruta": "mmproj-F16.gguf", "tam": None}]})
        self.assertEqual((sal["repo"], sal["bytes_a_descargar"]), (REPO, None))

    def test_un_modelo_eliminado_durante_la_prueba_no_deja_ajustes_sueltos(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        self.durante = {2: lambda: self._ajustes({})}
        self.assertEqual((self.pedir("borrador")["estado"], self.ajustes()), ("fallido", {}))

    def test_lo_que_se_confirma_es_esa_pieza_y_no_una_descarga(self):
        """Si el archivo desaparece entre enseñarlo y confirmarlo, no se baja otro con la misma aprobación."""
        cola, ruta = Cola(), self._gguf("mmproj-F16.gguf", "clip")
        huella = self.mm.preparar({"version_contrato": 1, "modelo_id": "m", "clase": "vision", "activar": True})[
            "confirmacion"]["huella"]
        os.remove(ruta)
        sal = self.pedir("vision", cola=cola, huella=huella, info=self.hub_con("mmproj-F16.gguf"))
        self.assertEqual((sal["error"]["codigo"], cola.filas), ("confirmacion", []))

    def test_el_respaldo_no_tapa_que_con_la_pieza_no_arranca(self):
        con_respaldo = json.loads(json.dumps(self.over))
        con_respaldo["m"]["respaldo"] = con_respaldo["m"]["motores"]["llamacpp"]["respaldo"] = "otro"
        self._ajustes(con_respaldo)
        self._gguf("dflash-modelo.gguf", "dflash")
        self.pedir("borrador")
        self.assertEqual([s for s in self.probadas if "respaldo" in s], [])

    # ── Apagar lo justo y caber ──
    def test_no_apaga_un_modelo_que_responde_ni_si_hay_otra_prueba(self):
        borrador = self._gguf("dflash-modelo.gguf", "dflash")
        for self.cargado, self.otra_prueba in (({"id": "m", "activo": True, "trabajando": True}, None),
                                               ({"id": "m", "activo": True}, "hay otra prueba en marcha")):
            self.assertEqual(self.mm.aplicar("m", "borrador", borrador)["estado"], "pendiente")
        self.assertEqual((self.ordenes, self.probadas), ([], []))

    def test_no_se_apaga_un_modelo_una_y_otra_vez_para_nada(self):
        self._en_espera()
        self.cargado = {"id": "m", "activo": True}
        self.resultados = [("aplazada", "no cabe", None)] * 5
        for _ in range(5):
            self.assertEqual(self.alta.reintentar_pendientes()[0]["estado"], "pendiente")
        self.assertEqual(self.ordenes.count(("descargar", "m")), self.mm.MAX_APAGADOS)
        self.cargado, self.resultados = {}, [("ok", "", 40.0), ("ok", "", 72.5)]
        self.assertEqual(self.alta.reintentar_pendientes()[0]["estado"], "ok")

    def test_la_memoria_cuenta_la_pieza_al_probar_y_al_usarla(self):
        from gestor_modelos import gestion
        con_reserva = json.loads(json.dumps(self.over))
        con_reserva["m"]["motores"]["llamacpp"]["reserva_memoria_gib"] = 1.5
        for ajustes, antes in ((self.over, None), (con_reserva, 1.5)):
            self.setUp()
            ajustes = json.loads(json.dumps(ajustes).replace(ajustes["m"]["pesos"], self.pesos))
            self._ajustes(ajustes)
            os.truncate(self._gguf("dflash-modelo.gguf", "dflash"), 256 * 1024**2)
            self.pedir("borrador")
            self.assertEqual([s.get("reserva_memoria_gib") for s in self.probadas], [antes, (antes or 0) + 0.25])
            suyo = self.ajustes()["m"]["motores"]["llamacpp"]
            self.assertEqual(suyo["reserva_memoria_gib"], (antes or 0) + 0.25)
            gestion._validar_claves_override(self.ajustes()["m"])
            self.pedir("borrador", False)
            self.assertEqual(self.ajustes(), ajustes)

    def _con_reserva(self, archivo="dflash-modelo.gguf"):
        """Activa un borrador de 0,25 GiB: las reservas con las que se hizo cada prueba y la que quedó guardada."""
        os.truncate(self._gguf(archivo, "dflash"), 256 * 1024**2)
        self.probadas.clear()
        self.resultados = [("ok", "", 40.0), ("ok", "", 72.5)]
        self.pedir("borrador")
        return [s.get("reserva_memoria_gib") for s in self.probadas], \
            self.ajustes()["m"]["motores"]["llamacpp"].get("reserva_memoria_gib")

    def test_volver_a_activarla_sigue_contando_su_memoria_una_vez(self):
        with mock.patch.object(self.mm, "_sincronizar", lambda: False):   # el catálogo no se entera
            self.assertEqual(self._con_reserva(), ([None, 0.25], 0.25))
        self.assertEqual(self._con_reserva(), ([None, 0.25], 0.25))
        self.pedir("borrador", False)
        self.assertEqual(self.ajustes(), self.over)
        # Y si el modelo se eliminó con ella puesta y ha vuelto.
        self._con_reserva()
        self._ajustes({})
        self._ajustes(self.over)
        self.assertEqual(self._con_reserva(), ([None, 0.25], 0.25))
        # Aunque vuelva con otra reserva, que no es la de la pieza.
        suya = json.loads(json.dumps(self.over))
        suya["m"]["motores"]["llamacpp"]["reserva_memoria_gib"] = 1.0
        self._ajustes(suya)
        self.assertEqual(self._con_reserva(), ([1.0, 1.25], 1.25))
        self.pedir("borrador", False)
        self.assertEqual(self.ajustes(), suya)
        self._ajustes(self.over)
        # Con su archivo perdido, los ajustes la llevan todavía: otra en su lugar no se suma a ella ni deja rastro suyo.
        self._con_reserva()
        os.remove(f"{self.snap}/dflash-modelo.gguf")
        self.assertEqual(self._con_reserva("dflash-otro.gguf"), ([0.25, 0.25], 0.25))
        self.pedir("borrador", False)
        self.assertEqual(self.ajustes(), self.over)

    def test_dos_mejoras_suman_su_memoria_aunque_el_catalogo_vaya_por_detras(self):
        with mock.patch.object(self.mm, "_sincronizar", lambda: False):
            self._con_reserva()
        os.truncate(self._gguf("mmproj-F16.gguf", "clip"), 512 * 1024**2)
        self.resultados = [("ok", "", 40.0), ("ok", "", 50.0)]
        self.pedir("vision")
        self.assertEqual(self.ajustes()["m"]["motores"]["llamacpp"]["reserva_memoria_gib"], 0.75)
        self.pedir("borrador", False)
        self.assertEqual(self.ajustes()["m"]["motores"]["llamacpp"]["reserva_memoria_gib"], 0.5)

    def test_la_reserva_que_pone_el_catalogo_no_se_pierde(self):
        """La de todo el modelo o la que calcula el escaneo no están en la parte del motor."""
        comun = json.loads(json.dumps(self.over))
        comun["m"]["reserva_memoria_gib"] = 1.0
        self._ajustes(comun)
        self.assertEqual(self._con_reserva(), ([1.0, 1.25], 1.25))
        self._ajustes(self.over)
        self.mm._anotar("m", "borrador", activa=False)
        catalogo = self.util.leer_json(rutas.CATALOGO, {})
        catalogo["m"]["reserva_memoria_gib"] = 1.0
        self.util.guardar_json(rutas.CATALOGO, catalogo)
        self.assertEqual(self._con_reserva(), ([1.0, 1.25], 1.25))

    def test_no_se_dice_activada_ni_quitada_si_el_catalogo_no_se_ha_enterado(self):
        """La sincronización sale bien aunque uno de sus pasos falle o se salte la pasada."""
        from gestor_modelos import idioma
        self._gguf("dflash-modelo.gguf", "dflash")
        with mock.patch.object(self.mm, "_sincronizar", lambda: True):
            self.assertEqual(self.pedir("borrador")["paso"], idioma.texto("mejora_activada_luego"))
            self.alta.publicar()
            self.assertEqual(self.pedir("borrador", False)["paso"], idioma.texto("mejora_quitada_sin_aplicar"))

    # ── Cancelar «Probar los modelos pendientes» ──
    def test_cancelar_no_descarta_lo_que_esperaba(self):
        from gestor_modelos import mantenimiento_app
        _, jid = self._en_espera()
        self.cargado = {"id": "m", "activo": True}
        self.alta.guardar_pendiente("z", {"tipo": "mejora", "clase": "borrador", "ruta": "x"})
        antes = self.util.leer_json(self.alta.PENDIENTES, {})

        def cancelar():
            raise self.tm.Cancelada()
        self.durante = {1: cancelar}
        with self.assertRaises(self.tm.Cancelada):
            mantenimiento_app._reintentar_real(mantenimiento_app._pendientes_real())
        self.assertEqual(self.util.leer_json(self.alta.PENDIENTES, {}), antes)
        self.assertEqual((self.tm.leer(jid)["estado"], bool(self.tm.leer(jid)["meta"]["aplazado"])), ("completado", True))
        self.assertEqual(self.ordenes, [("descargar", "m"), ("cargar", "m")])

    def test_cancelar_tampoco_descarta_una_actualizacion_que_esperaba(self):
        nuevo = self._version_nueva()
        self.alta.guardar_pendiente("m", {"tipo": "actualizacion", "repo": REPO, "sha": B, "snapshot": nuevo, "origen": {}})

        def cancelar():
            raise self.tm.Cancelada()
        self.durante = {1: cancelar}
        with self.assertRaises(self.tm.Cancelada):
            self.alta.reintentar_pendientes()
        self.assertEqual(self.util.leer_json(self.alta.PENDIENTES, {})["m"]["tipo"], "actualizacion")
        self.assertEqual(self.ajustes(), self.over)

    # ── Lo que hay que bajar ──
    def hub_con(self, *archivos, en=(A,)):
        self.pedidas = []

        def info_hf(repo, revision):
            self.pedidas.append(revision)
            sha = revision or B
            return {"sha": sha, "archivos": [{"ruta": a, "tam": 900, "sha256": SHA} for a in archivos if sha in en]}
        return info_hf

    def test_lo_que_falta_dice_antes_cuanto_ocupa_y_no_baja_nada_sin_confirmar(self):
        cola = Cola()
        datos = {"version_contrato": 1, "modelo_id": "m", "clase": "vision", "activar": True}
        sal = self.mm.ejecutar(datos, info_hf=self.hub_con("mmproj-F16.gguf"), descargas_mod=cola)
        self.assertEqual((sal["estado"], sal["archivo"], sal["bytes_a_descargar"], sal["repo"]),
                         ("preparado", "mmproj-F16.gguf", 900, REPO))
        self.assertEqual(self.pedir("vision", cola=cola, huella="0" * 64, info=self.hub_con("mmproj-F16.gguf"))
                         ["error"]["codigo"], "confirmacion")
        self.assertEqual((cola.filas, self.tm.listar()), ([], []))
        # Quien no ha preguntado por la bajada no la consigue.
        self.assertEqual(self.pedir("vision", solo_en_disco=True)["error"]["codigo"], "hay_que_bajarla")

    def test_se_baja_de_la_revision_instalada_y_si_no_de_la_que_la_tenga(self):
        cola = Cola()
        self.pedir("vision", cola=cola, info=self.hub_con("mmproj-F16.gguf"))
        self.assertEqual(cola.filas[0]["entrada"], {
            "origen": "hf", "repo": REPO, "revision": A, "archivos_fijos": ["mmproj-F16.gguf"],
            "mejora": {"modelo_id": "m", "clase": "vision"}})
        self.assertEqual((cola.lanzados, set(self.pedidas)), (1, {A}))   # al preparar y al confirmar
        self.setUp()
        cola = Cola()
        self.pedir("vision", cola=cola, info=self.hub_con("mmproj-F16.gguf", en=(B,)))
        self.assertEqual(cola.filas[0]["entrada"]["revision"], B)
        self.setUp()
        self.assertEqual(self.pedir("vision", info=self.hub_con())["error"]["codigo"], "sin_pieza")
        self.assertEqual(self.pedir("vision", info=mock.Mock(side_effect=OSError))["error"]["codigo"], "red")

    def test_la_cola_baja_solo_la_pieza_la_prueba_con_su_modelo_y_la_activa(self):
        from gestor_modelos import hf, indice_instalados
        cola = Cola()
        jid = self.pedir("vision", cola=cola, info=self.hub_con("mmproj-F16.gguf"))["job_id"]
        self.util.guardar_json(self.descargas.COLA, [{**cola.filas[0], "bytes_hechos": 0}])
        info = {"repo": REPO, "sha": A, "tags": [], "config": {}, "pipeline_tag": "text-generation", "library_name": None,
                "archivos": [{"ruta": "mmproj-F16.gguf", "tam": 900, "sha256": SHA},
                             {"ruta": "modelo-Q4_K_M.gguf", "tam": 5, "sha256": SHA}]}
        bajados = []

        def descargar(repo, sha, patrones, *_, **__):
            bajados.extend(patrones)
            self._gguf("mmproj-F16.gguf", "clip")
            return self.snap
        with (mock.patch.object(hf, "info_modelo", lambda *_: info), mock.patch.object(hf, "descargar", descargar),
              mock.patch.object(hf, "verificar", lambda *_, **__: []), mock.patch.object(rutas, "exigir_nvme", lambda: None),
              mock.patch.object(self.descargas.credenciales, "leer", lambda _: None),
              mock.patch.object(self.descargas, "_espacio", lambda *_: None),
              mock.patch.object(indice_instalados, "anotar_hf", lambda _: None)):
            self.descargas._procesar(self.descargas.cola()[0])
        self.assertEqual(bajados, ["mmproj-F16.gguf"])
        self.assertEqual(self.descargas.cola()[0]["estado"], "hecho", self.descargas.cola()[0]["mensaje"])
        # El registro se cierra solo, aunque nadie pregunte por el trabajo.
        self.assertEqual(self.tm.leer(jid)["estado"], "completado")
        self.assertEqual((self.catalogo()["vision"], self.catalogo()["mmproj"]), (True, f"{self.snap}/mmproj-F16.gguf"))
        # Quitarla no la borra; junto a los pesos, sin esto el catálogo la encendería sola.
        self.pedir("vision", False)
        self.assertEqual((self.catalogo()["vision"], os.path.isfile(f"{self.snap}/mmproj-F16.gguf")), (False, True))

    def test_una_descarga_se_puede_cancelar_y_una_prueba_no(self):
        cola = Cola()
        jid = self.pedir("vision", cola=cola, info=self.hub_con("mmproj-F16.gguf"))["job_id"]
        cola.filas[0]["estado"] = "probando"
        self.assertEqual(self.mm.cancelar(jid, descargas_mod=cola)["error"]["codigo"], "no_cancelable")
        cola.filas[0]["estado"] = "descargando"
        self.assertEqual(self.mm.cancelar(jid, descargas_mod=cola)["estado"], "cancelado")
        self.assertIsNone(self.mm.cancelar("no-existe", descargas_mod=cola))

    # ── Cuándo no ──
    def test_una_vision_que_no_ve_no_se_activa(self):
        from gestor_modelos import prueba_vision
        self._gguf("mmproj-F16.gguf", "clip")
        with mock.patch.object(prueba_vision, "resultado", lambda *_: {"estado": prueba_vision.NO_APTO}):
            self.assertEqual(self.pedir("vision")["estado"], "fallido")
        self.assertEqual(self.ajustes(), self.over)

    def test_otro_motor_no_la_lee_y_la_que_ya_usa_no_se_repite(self):
        self._gguf("dflash-modelo.gguf", "dflash")
        con_dos = json.loads(json.dumps(self.over))
        con_dos["m"]["motores"]["mlx-serve"] = {"motor": "mlx-serve", "ruta": self.snap, "pesos": self.pesos}
        con_dos["m"]["motor_elegido"] = "mlx-serve"
        self._ajustes(con_dos)
        self.assertEqual(self.pedir("borrador")["error"]["codigo"], "motor")
        self._ajustes(self.over)
        self.pedir("borrador")
        self.assertEqual(self.pedir("borrador")["error"]["codigo"], "ya_activa")
        # Si después se elige el otro motor, la mejora deja de contar como activada.
        ajustes = self.ajustes()
        ajustes["m"]["motores"]["mlx-serve"] = con_dos["m"]["motores"]["mlx-serve"]
        ajustes["m"]["motor_elegido"] = "mlx-serve"
        self._ajustes(ajustes)
        self.assertIsNone(self.mm.activada("m", self.catalogo(), "borrador"))

    def test_actualizar_el_modelo_despues_trae_tambien_la_pieza(self):
        from gestor_modelos import actualizar_modelo
        self._gguf("dflash-modelo.gguf", "dflash")
        self.pedir("borrador")
        info = {"sha": B, "archivos": [{"ruta": r, "tam": 9, "sha256": SHA} for r in
                                       ("modelo-Q4_K_M.gguf", "dflash-modelo.gguf", "otro.gguf")]}
        plan, _ = actualizar_modelo._plan_hf("m", {"instalado": {"repo": REPO, "revision": A},
                                                   "disponible": {"revision": B}}, lambda *_: info)
        self.assertEqual([x["nombre"] for x in plan["plan"]["archivos"]], ["modelo-Q4_K_M.gguf", "dflash-modelo.gguf"])
        nuevo = self.snap.replace(A, B)
        self._gguf("modelo-Q4_K_M.gguf", "qwen3", nuevo)
        self._gguf("dflash-modelo.gguf", "dflash", nuevo)
        self.resultados = [("ok", "", 80.0)]
        self.alta.actualizar("m", REPO, B, nuevo, {"archivos": ["modelo-Q4_K_M.gguf", "dflash-modelo.gguf"]})
        self.assertEqual(self.catalogo()["draft_gguf"], f"{nuevo}/dflash-modelo.gguf")
        self.assertTrue(self.mm.activada("m", self.catalogo(), "borrador"))

    def test_quitar_tras_actualizar_no_devuelve_la_ruta_de_la_version_anterior(self):
        con_vision = json.loads(json.dumps(self.over))
        proyector = self._gguf("mmproj-F16.gguf", "clip")
        con_vision["m"]["motores"]["llamacpp"].update(vision=False, mmproj=proyector)
        self._ajustes(con_vision)
        self.pedir("vision")
        nuevo = proyector.replace(A, B)
        self._gguf("mmproj-F16.gguf", "clip", os.path.dirname(nuevo))
        self.alta.actualizar("m", REPO, B, self._version_nueva(), {"archivos": ["modelo-Q4_K_M.gguf", "mmproj-F16.gguf"]})
        self.pedir("vision", False)
        suyo = self.ajustes()["m"]["motores"]["llamacpp"]
        self.assertEqual((suyo["vision"], suyo["mmproj"]), (False, nuevo))

    def test_el_respaldo_de_un_modelo_con_borrador_se_puede_restaurar(self):
        from gestor_modelos import gestion
        gestion._validar_claves_override({"motor": "llamacpp", "draft_gguf": "d.gguf", "spec_type": "draft-dflash"})

    def test_entrada_y_despacho(self):
        from gestor_modelos import app_api
        pedir = lambda datos: app_api.despachar(["mejora-modelo", "--json-stdin"], stdin=io.StringIO(json.dumps(datos)))
        bueno = {"version_contrato": 1, "modelo_id": "m", "clase": "borrador", "activar": True}
        for malo in ({}, {**bueno, "clase": "lora"}, {**bueno, "activar": "si"}, {**bueno, "modelo_id": "../x"}):
            self.assertEqual(pedir(malo)["error"]["codigo"], "entrada")
        self.assertEqual(pedir({**bueno, "modelo_id": "otro"})["error"]["codigo"], "modelo")
        self._gguf("dflash-modelo.gguf", "dflash")
        self.assertEqual(pedir(bueno)["estado"], "preparado")
        sin_firma = pedir({**bueno, "confirmacion": {"confirmado": True, "huella": pedir(bueno)["confirmacion"]["huella"]}})
        self.assertEqual((sin_firma["estado"], self.tm.listar()), ("error", []))


if __name__ == "__main__":
    unittest.main()
