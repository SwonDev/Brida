"""Aplicar una actualización. En un subproceso con GESTOR_PRUEBA y una caché de HF temporal; el Hub, la cola y la
prueba de motor son dobles: ni red, ni descargas, ni modelos cargados."""
from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import _sin_procesos, entorno  # noqa: E402
from gestor_modelos import borrado_temporales, firmas, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
A, B = "a" * 40, "b" * 40
SHA1, SHA2, SHA3 = "1" * 64, "2" * 64, "3" * 64
REPO = "org/modelo"


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_actualizar", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env=entorno.entorno_aislado(sandbox=borrado_temporales.sandbox_fresca(self, "gestor-b18b-", rutas.NVME_PRUEBAS), GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"))
        self.assertEqual(r.returncode, 0, r.stdout[-2500:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class ColaDoble:
    def __init__(self):
        self.t, self.lanzados, self.cancelados, self.encolados = None, 0, [], []

    def encolar(self, entrada, resumen=None):
        self.encolados.append(entrada)
        self.t = {"id": f"cola{len(self.encolados)}", "entrada": entrada, "estado": "en cola", "mensaje": "en cola"}
        return dict(self.t)

    def cola(self):
        return [dict(self.t)] if self.t else []

    def lanzar_trabajador(self):
        self.lanzados += 1

    def cancelar(self, tid):
        self.cancelados.append(tid)
        if self.t and self.t["id"] == tid:
            self.t["estado"] = "cancelado"


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestB18b(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import actualizaciones, actualizar_modelo, alta, rutas, trabajos, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        _sin_procesos.poner(self)
        self.am, self.alta, self.rutas, self.util, self.tm = actualizar_modelo, alta, rutas, util, trabajos
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-b18b-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        self.hub = borrado_temporales.sandbox_fresca(self, "hub-", rutas.NVME_PRUEBAS)
        parche = mock.patch.object(rutas, "HF_HUB", self.hub)
        parche.start()
        self.addCleanup(parche.stop)
        for ruta in (rutas.OVERRIDES, rutas.CATALOGO, actualizaciones.CACHE, alta.PENDIENTES):
            if os.path.exists(ruta):
                os.remove(ruta)
        d = rutas.estado("trabajos")
        if os.path.isdir(d):
            for n in os.listdir(d):
                os.remove(os.path.join(d, n))
        self.repo_dir = os.path.join(self.hub, "models--org--modelo")
        self.viejo = self._snapshot(A, {"model.safetensors": SHA1, "config.json": SHA3})
        self.nuevo = os.path.join(self.repo_dir, "snapshots", B)
        enlaces = alta.ENLACES_MLX
        os.makedirs(enlaces, exist_ok=True)
        self.enlace = os.path.join(enlaces, "modelo")
        if os.path.lexists(self.enlace):
            os.unlink(self.enlace)
        os.symlink(self.viejo, self.enlace)
        self.over = {"modelo": {
            "contexto": 32768, "ventana_harness": 32768, "razonamiento": "off", "motor_elegido": "omlx",
            "motor": "omlx", "ruta": self.viejo, "tok_s_medido": 155.8, "notas": "alta",
            "motores": {"omlx": {"motor": "omlx", "ruta": self.viejo, "tok_s_medido": 155.8},
                        "mlx-serve": {"motor": "mlx-serve", "ruta": self.enlace, "pesos": self.viejo}},
            "origen_descarga": {"fuente": "huggingface", "repo": REPO, "commit": A,
                                "archivos": ["config.json", "model.safetensors"]}}}
        util.guardar_json(rutas.OVERRIDES, self.over)
        util.guardar_json(rutas.CATALOGO, {"modelo": {**self.over["modelo"], "origen": "override"}})
        util.guardar_json(actualizaciones.CACHE, {"ts": 1.0, "modelos": [
            {"id": "modelo", "origen": "huggingface", "instalado": {"repo": REPO, "revision": A},
             "estado": "actualizacion", "disponible": {"revision": B, "cambia_pesos": True}},
            {"id": "otro", "origen": "huggingface", "instalado": {"repo": "x/y", "revision": A}, "estado": "al_dia"}]})

    def _snapshot(self, sha, archivos):
        snap = os.path.join(self.repo_dir, "snapshots", sha)
        blobs = os.path.join(self.repo_dir, "blobs")
        os.makedirs(snap, exist_ok=True)
        os.makedirs(blobs, exist_ok=True)
        for nombre, blob in archivos.items():
            with open(os.path.join(blobs, blob), "wb") as f:
                f.write(b"x" * 10)
            if not os.path.lexists(os.path.join(snap, nombre)):
                os.symlink(os.path.join("..", "..", "blobs", blob), os.path.join(snap, nombre))
        return snap

    def info(self, sha_pesos=SHA2, quitar=()):
        def info_hf(repo, revision):
            archivos = [{"ruta": "model.safetensors", "tam": 100, "sha256": sha_pesos},
                        {"ruta": "config.json", "tam": 2, "sha256": None}]
            return {"sha": revision, "archivos": [a for a in archivos if a["ruta"] not in quitar]}
        return info_hf

    # ── preparar ──
    def test_preparar_plan_conserva_y_huella(self):
        sal = self.am.preparar({"version_contrato": 1, "modelo_id": "modelo"}, info_hf=self.info())
        self.assertEqual((sal["estado"], sal["error"]), ("preparado", None))
        p = sal["plan"]
        self.assertEqual((p["de"], p["a"], p["destino"]), ({"revision": A}, {"revision": B}, self.nuevo))
        self.assertEqual({x["nombre"]: x["reutilizado"] for x in p["archivos"]},
                         {"config.json": False, "model.safetensors": False})
        self.assertEqual(p["bytes_a_descargar"], 102)
        self.assertEqual(sal["conserva"], {"contexto": 32768, "motor_elegido": "omlx",
                                           "ajustes": ["contexto", "razonamiento", "ventana_harness"]})
        self.assertEqual(sal["anterior"], {"revision": A, "ruta": self.viejo})
        self.assertTrue(sal["confirmacion"]["requerida"] and len(sal["confirmacion"]["huella"]) == 64)
        mismo = self.am.preparar({"version_contrato": 1, "modelo_id": "modelo"}, info_hf=self.info(sha_pesos=SHA1))
        self.assertTrue(next(x for x in mismo["plan"]["archivos"] if x["nombre"] == "model.safetensors")["reutilizado"])
        self.assertNotEqual(mismo["confirmacion"]["huella"], sal["confirmacion"]["huella"])

    def test_preparar_rechaza_lo_que_no_se_puede_actualizar(self):
        casos = {"al_dia": {"version_contrato": 1, "modelo_id": "otro"},
                 "b18": {"version_contrato": 1, "modelo_id": "no-existe"},
                 "entrada": {"version_contrato": 1, "modelo_id": "../x"}}
        for codigo, datos in casos.items():
            self.assertEqual(self.am.preparar(datos, info_hf=self.info())["error"]["codigo"], codigo)
        sal = self.am.preparar({"version_contrato": 1, "modelo_id": "modelo"},
                               info_hf=self.info(quitar=("model.safetensors",)))
        self.assertEqual(sal["error"]["codigo"], "incompatible")
        self.util.guardar_json(self.rutas.OVERRIDES, {})
        self.assertEqual(self.am.preparar({"version_contrato": 1, "modelo_id": "modelo"}, info_hf=self.info())
                         ["error"]["codigo"], "no_soportado")

    # ── ejecutar y estado ──
    def _ejecutar(self, cola, huella=None):
        datos = {"version_contrato": 1, "modelo_id": "modelo"}
        hv = huella or self.am.preparar(datos, info_hf=self.info())["confirmacion"]["huella"]
        conf = _firma_clave.confirmacion(firmas, self.clave, "actualizar_modelo.ejecutar", hv)
        return self.am.ejecutar({**datos, "confirmacion": conf}, info_hf=self.info(),
                                descargas_mod=cola)

    def test_ejecutar_exige_la_huella_y_encola_los_mismos_archivos(self):
        cola = ColaDoble()
        sal = self._ejecutar(cola, huella="0" * 64)
        self.assertEqual((sal["error"]["codigo"], cola.encolados), ("confirmacion", []))
        sal = self._ejecutar(cola)
        self.assertEqual((sal["estado"], sal["tipo"], cola.lanzados), ("aceptado", "actualizar_modelo", 1))
        self.assertEqual(cola.encolados[0], {"origen": "hf", "repo": REPO, "revision": B, "actualiza": "modelo",
                                             "archivos_fijos": ["config.json", "model.safetensors"]})
        self.assertTrue(sal["confirmacion"]["confirmado"])
        otra = self._ejecutar(cola)
        self.assertEqual(otra["error"]["codigo"], "ocupado")

    def test_estado_sigue_la_cola_y_ofrece_borrar_la_anterior(self):
        cola = ColaDoble()
        jid = self._ejecutar(cola)["job_id"]
        for estado_cola, esperado in (("descargando", "descargando"), ("verificando", "verificando"),
                                      ("probando", "probando")):
            cola.t["estado"] = estado_cola
            self.assertEqual(self.am.estado(jid, descargas_mod=cola)["estado"], esperado)
        cola.t.update(estado="hecho", mensaje="actualizado")
        self.assertFalse(self.am.estado(jid, descargas_mod=cola)["anterior"]["borrable"], "el catálogo aún la nombra")
        self._pasar_a_la_nueva()
        sal = self.am.estado(jid, descargas_mod=cola)
        self.assertEqual((sal["estado"], sal["revertido"], sal["error"]), ("completado", False, None))
        ant = sal["anterior"]
        self.assertEqual((ant["revision"], ant["ruta"], ant["borrable"]), (A, self.viejo, True))
        self.assertEqual(ant["huella_borrado"], self.am.huella_borrado("modelo", {"revision": A, "ruta": self.viejo},
                                                                       ant["bytes"]))
        cola.t = None   # la cola lo olvida (24 h): el registro lo conserva
        despues = self.am.estado(jid, descargas_mod=cola)
        self.assertEqual((despues["estado"], despues["anterior"]["revision"]), ("completado", A))

    def test_estado_revertido_y_aplazado(self):
        cola = ColaDoble()
        jid = self._ejecutar(cola)["job_id"]
        cola.t.update(estado="fallo", mensaje="no pasó la prueba", revertido=True)
        sal = self.am.estado(jid, descargas_mod=cola)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["revertido"], sal["anterior"]),
                         ("fallido", "prueba", True, None))
        self.setUp()
        cola = ColaDoble()
        jid = self._ejecutar(cola)["job_id"]
        cola.t.update(estado="pendiente", mensaje="hay modelos respondiendo")
        sal = self.am.estado(jid, descargas_mod=cola)
        self.assertEqual((sal["estado"], sal["aplazado"]), ("completado", {"motivo": "hay modelos respondiendo"}))

    def test_trabajo_estado_y_cancelar_por_b8(self):
        from gestor_modelos import ejecutar_plan
        cola = ColaDoble()
        jid = self._ejecutar(cola)["job_id"]
        with mock.patch.object(self.am, "estado", lambda j, descargas_mod=None: {"de": "b18b", "job": j}):
            self.assertEqual(ejecutar_plan.estado(jid), {"de": "b18b", "job": jid})
        sal = self.am.cancelar(jid, descargas_mod=cola)
        self.assertEqual((sal["estado"], cola.cancelados), ("cancelado", [jid]))
        cola2 = ColaDoble()
        self.setUp()
        jid = self._ejecutar(cola2)["job_id"]
        cola2.t["estado"] = "probando"
        self.assertEqual(self.am.cancelar(jid, descargas_mod=cola2)["error"]["codigo"], "cancelacion_no_segura")

    # ── alta.actualizar ──
    def _probar(self, resultado):
        falso = types.SimpleNamespace(probar_spec=lambda spec, ident: (self.specs.append(spec), resultado)[1])
        self.specs = []
        return mock.patch.dict(sys.modules, {"motores_prueba": falso})

    def test_alta_actualizar_sustituye_con_el_mismo_id_y_conserva(self):
        self._snapshot(B, {"model.safetensors": SHA2, "config.json": SHA3})
        with self._probar(("ok", "prueba", 160.2)), \
                mock.patch.object(self.alta.subprocess, "run") as publicar:
            r = self.alta.actualizar("modelo", REPO, B, self.nuevo, {"fecha": "hoy"})
        self.assertEqual((r["estado"], r["anterior"]), ("ok", {"revision": A, "ruta": self.viejo}))
        self.assertEqual(self.specs[0]["ruta"], self.nuevo)                 # probado con la ruta nueva
        self.assertEqual((self.specs[0]["motor"], self.specs[0]["contexto"]), ("omlx", 32768))
        e = self.util.leer_json(self.rutas.OVERRIDES, {})["modelo"]
        self.assertEqual((e["motor_elegido"], e["contexto"], e["razonamiento"]), ("omlx", 32768, "off"))
        self.assertEqual((e["ruta"], e["motores"]["omlx"]["ruta"], e["motores"]["mlx-serve"]["pesos"]),
                         (self.nuevo, self.nuevo, self.nuevo))
        self.assertEqual((e["origen_descarga"]["commit"], e["origen_descarga"]["anterior"]), (B, A))
        self.assertEqual((e["tok_s_medido"], e["motores"]["omlx"]["tok_s_medido"]), (160.2, 160.2))
        self.assertEqual(os.readlink(self.enlace), self.nuevo)              # el enlace de mlx-serve, a la nueva
        self.assertTrue(os.path.isdir(self.viejo))                           # la anterior sigue en disco
        publicar.assert_called_once_with([self.rutas.orden_propia("mcode-catalogo")],
                                         env=mock.ANY, capture_output=True, timeout=300)

    def test_alta_actualizar_si_la_prueba_falla_vuelve_a_la_anterior(self):
        self.over["modelo"]["motor_elegido"] = "mlx-serve"
        self.util.guardar_json(self.rutas.OVERRIDES, self.over)
        antes = self.util.leer_json(self.rutas.OVERRIDES, {})
        with self._probar(("fallo", "no arranca", None)):
            r = self.alta.actualizar("modelo", REPO, B, self.nuevo, {})
        self.assertEqual((r["estado"], r["revertido"]), ("fallo", True))
        self.assertEqual(self.util.leer_json(self.rutas.OVERRIDES, {}), antes)   # el catálogo no se tocó
        self.assertEqual(os.readlink(self.enlace), self.viejo)                    # el enlace, deshecho
        self.assertEqual(self.specs[0]["ruta"], self.enlace)                      # se probó por el enlace repuntado

    def test_alta_actualizar_aplazada_queda_pendiente(self):
        with self._probar(("aplazada", "hay modelos respondiendo: Inkling 2 Mini", None)):
            r = self.alta.actualizar("modelo", REPO, B, self.nuevo, {}, trabajo="cola1")
        self.assertEqual(r["estado"], "pendiente")
        p = self.util.leer_json(self.alta.PENDIENTES, {})["modelo"]
        self.assertEqual((p["tipo"], p["sha"], p["trabajo"]), ("actualizacion", B, "cola1"))
        self.assertEqual(self.util.leer_json(self.rutas.OVERRIDES, {})["modelo"]["origen_descarga"]["commit"], A)

    # ── borrar la anterior ──
    def _pasar_a_la_nueva(self):
        """Como lo deja `alta.actualizar`: el catálogo y el enlace de mlx-serve van a la revisión nueva."""
        for catalogo in (self.rutas.CATALOGO, self.rutas.OVERRIDES):
            self.util.guardar_json(catalogo, {"modelo": {"ruta": self.nuevo}})
        os.unlink(self.enlace)
        os.symlink(self.nuevo, self.enlace)

    def _completada(self):
        self._snapshot(B, {"model.safetensors": SHA2, "config.json": SHA3})   # config.json igual: blob compartido
        cola = ColaDoble()
        jid = self._ejecutar(cola)["job_id"]
        cola.t.update(estado="hecho", mensaje="ok")
        self._pasar_a_la_nueva()
        return self.am.estado(jid, descargas_mod=cola)

    def test_borrar_anterior_solo_con_huella_y_sin_tocar_lo_compartido(self):
        sal = self._completada()
        datos = {"version_contrato": 1, "modelo_id": "modelo", "revision": A}
        sin = self.am.borrar_anterior(datos)
        self.assertEqual((sin["error"]["codigo"], sin["confirmacion"]["huella"]),
                         ("confirmacion", sal["anterior"]["huella_borrado"]))
        self.assertTrue(os.path.isdir(self.viejo))
        falsa = self.am.borrar_anterior({**datos, "confirmacion": {"confirmado": True, "huella": "0" * 64}})
        self.assertEqual(falsa["error"]["codigo"], "confirmacion")
        conf = _firma_clave.confirmacion(
            firmas, self.clave, "actualizar_modelo.borrar_anterior", sal["anterior"]["huella_borrado"]
        )
        r = self.am.borrar_anterior({**datos, "confirmacion": conf})
        self.assertEqual(r["estado"], "borrado")
        self.assertFalse(os.path.exists(self.viejo))
        self.assertFalse(os.path.exists(os.path.join(self.repo_dir, "blobs", SHA1)))   # solo de la anterior
        self.assertTrue(os.path.exists(os.path.join(self.repo_dir, "blobs", SHA3)))    # compartido con la nueva
        self.assertTrue(os.path.isdir(self.nuevo))
        self.assertEqual(self.am.borrar_anterior(datos)["error"]["codigo"], "sin_anterior")

    def test_borrar_anterior_que_aun_se_usa_no_se_borra(self):
        sal = self._completada()
        self.util.guardar_json(self.rutas.CATALOGO, {"modelo": {"ruta": self.nuevo}, "otro": {"ruta": self.viejo}})
        conf = _firma_clave.confirmacion(
            firmas, self.clave, "actualizar_modelo.borrar_anterior", sal["anterior"]["huella_borrado"]
        )
        r = self.am.borrar_anterior({"version_contrato": 1, "modelo_id": "modelo", "confirmacion": conf})
        self.assertEqual(r["error"]["codigo"], "en_uso")
        self.assertTrue(os.path.isdir(self.viejo))

    # ── la cola: los mismos archivos de la revisión nueva ──
    def test_cola_prepara_los_mismos_archivos(self):
        from gestor_modelos import descargas, hf
        info = {"repo": REPO, "sha": B, "archivos": [{"ruta": "model.safetensors", "tam": 100, "sha256": SHA2},
                                                     {"ruta": "config.json", "tam": 2, "sha256": None},
                                                     {"ruta": "model-q2.gguf", "tam": 5, "sha256": SHA3}],
                "tags": [], "config": {}, "pipeline_tag": "text-generation", "library_name": "mlx"}
        with mock.patch.object(hf, "info_modelo", lambda r, rev, t: info), \
                mock.patch.object(descargas.credenciales, "leer", lambda p: None):
            plan = descargas._preparar_actualizacion_hf({"repo": REPO, "revision": B,
                                                         "archivos_fijos": ["model.safetensors", "config.json"]})
            self.assertEqual((plan["sha"], plan["plan"]["archivos"], plan["bytes"]),
                             (B, ["model.safetensors", "config.json"], 102))
            with self.assertRaises(RuntimeError):
                descargas._preparar_actualizacion_hf({"repo": REPO, "revision": B, "archivos_fijos": ["otro.safetensors"]})
            with self.assertRaises(RuntimeError):
                descargas._preparar_actualizacion_hf({"repo": REPO, "revision": A, "archivos_fijos": ["config.json"]})

    def test_despacho(self):
        from gestor_modelos import app_api
        with mock.patch.object(self.am, "preparar", lambda d: {"v": "preparar"}), \
                mock.patch.object(self.am, "ejecutar", lambda d: {"v": "ejecutar"}), \
                mock.patch.object(self.am, "borrar_anterior", lambda d: {"v": "borrar"}):
            pedir = lambda argv, datos: app_api.despachar(argv, stdin=io.StringIO(json.dumps(datos)))
            self.assertEqual(pedir(["actualizar-modelo", "--json-stdin"], {"modelo_id": "m"}), {"v": "preparar"})
            self.assertEqual(pedir(["actualizar-modelo", "--json-stdin"],
                                   {"modelo_id": "m", "confirmacion": {"confirmado": True}}), {"v": "ejecutar"})
            self.assertEqual(pedir(["actualizar-modelo", "borrar-anterior", "--json-stdin"], {}), {"v": "borrar"})


if __name__ == "__main__":
    unittest.main()
