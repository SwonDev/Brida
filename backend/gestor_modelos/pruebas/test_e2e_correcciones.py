"""E2E del backend: regresiones de los fallos que encontró la prueba real de punta a punta.

- Civitai: los KB de los archivos son de 1024 bytes; `base_models` sin repetidos; ficha sin `version_id`, error claro.
- HF: Q4_0_4_4, Q4_0_4_8 y Q4_0_8_8 son cuantizaciones propias (con los bits por peso de Q4_0).
- Plan: permisos de Civitai como en la ficha; motor de un plan de chat con sus candidatos.
- Autopiloto: la migración ya hecha se diagnostica «correcto» y sus planes salen obsoletos.
"""
from __future__ import annotations

import os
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


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = tempfile.mkdtemp(prefix="gestor-e2e-", dir=rutas.NVME_PRUEBAS)
        biblioteca = os.path.join(sandbox, "nvme")   # la biblioteca existe con o sin el volumen del usuario
        os.makedirs(biblioteca)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_e2e_correcciones", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado(sandbox=sandbox),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class TestCivitai(unittest.TestCase):
    def test_kb_de_1024_y_bases_sin_repetir(self):
        from gestor_modelos import explorar
        archivo = {"id": 1, "name": "x.safetensors", "sizeKB": 223097.9921875, "type": "Model",
                   "hashes": {"SHA256": "A" * 64}, "primary": True, "metadata": {"format": "SafeTensor"}}
        m = {"id": 7, "name": "M", "type": "LORA", "nsfw": False, "stats": {},
             "modelVersions": [{"id": 3, "name": "v2", "baseModel": "SDXL 1.0", "files": [archivo], "images": []},
                               {"id": 2, "name": "v1", "baseModel": "SDXL 1.0", "files": [archivo], "images": []},
                               {"id": 1, "name": "v0", "baseModel": "Pony", "files": [archivo], "images": []}]}
        it = explorar._cv_lista(m)
        self.assertEqual(it["base_models"], ["SDXL 1.0", "Pony"])
        v = explorar._cv_version({**m["modelVersions"][0], "modelId": 7, "model": {"name": "M", "type": "LORA"}})
        self.assertEqual(v["archivos"][0]["bytes"], 228452344)   # el tamaño real del archivo de la prueba

    def test_ficha_sin_version_id(self):
        from gestor_modelos import explorar
        sal = explorar.explorar({"version_contrato": 1, "proveedor": "civitai", "operacion": "ficha",
                                 "referencia": {"modelo_id": "122359"}}, api={})
        self.assertEqual(sal["error"]["codigo"], "entrada")
        self.assertIn("version_id", sal["error"]["mensaje"])


class TestCuantizaciones(unittest.TestCase):
    def test_reempaquetados_arm(self):
        from gestor_modelos import explorar, hf
        for nombre, esperada in (("m-Q4_0_4_4.gguf", "Q4_0_4_4"), ("m-Q4_0_8_8.gguf", "Q4_0_8_8"),
                                 ("m-Q4_0.gguf", "Q4_0"), ("m-Q4_K_M.gguf", "Q4_K_M"), ("m-UD-Q4_K_XL.gguf", "UD-Q4_K_XL")):
            self.assertEqual(hf._cuantizacion(nombre), esperada)
            self.assertEqual(explorar.RE_CUANT.search(nombre).group(0).upper(), esperada)
        self.assertEqual(hf._familia("Q4_0_4_8"), ("Q4_0", False))


class TestPlan(unittest.TestCase):
    def preparado_chat(self):
        return {"origen": "hf", "repo": "org/modelo", "sha": "a" * 40,
                "clasificacion": {"tipo": "chat", "formato": "gguf", "vision": False, "motivo": "gguf"},
                "plan": {"archivos": ["m-Q8_0.gguf"], "bytes": 10 ** 8},
                "archivos_info": [{"ruta": "m-Q8_0.gguf", "bytes": 10 ** 8, "sha256": "b" * 64}],
                "bytes": 10 ** 8, "destino": None, "modalidad": "texto"}

    def test_motor_de_un_plan_de_chat(self):
        from gestor_modelos import app_api, motores

        class Api:
            def preparar(self, entrada):
                return TestPlan.preparado_chat(None)
        cands = [("mlx-serve", {}, True), ("llamacpp", {}, True), ("otro", {}, False)]
        with parches_motores.parchear(motores, "candidatos", lambda f, t: cands), \
                parches_motores.parchear(motores, "version_instalada", lambda i: "b1"):
            sal = app_api.planificar({"origen": "hf", "repo": "org/modelo"}, api=Api())
        self.assertEqual(sal["motor"]["id"], "llamacpp")                 # en GGUF, llama.cpp primero
        self.assertEqual(sal["motor"]["candidatos"], ["llamacpp", "mlx-serve"])
        self.assertTrue(sal["motor"]["instalado"])

    def test_permisos_de_civitai_en_el_plan(self):
        from gestor_modelos import app_api, explorar
        permisos = explorar._permisos({"allowNoCredit": False, "allowCommercialUse": ["Rent"], "allowDerivatives": True,
                                       "allowDifferentLicense": False})

        class Api:
            def preparar(self, entrada):
                return {"origen": "civitai", "version": 5, "file_id": 9, "modalidad": "imagen", "nombre": "L",
                        "tipo": "LORA", "base": "SDXL 1.0", "archivo": {"name": "l.safetensors", "hashes": {}},
                        "bytes": 10, "destino": None, "modelo_id": 4, "palabras": [], "permisos": permisos}
        sal = app_api.planificar({"origen": "civitai", "modelo": "4", "version": "5"}, api=Api())
        self.assertEqual(sal["permisos_civitai"], permisos)


class TestBenchmarkConcurrente(unittest.TestCase):
    def test_solo_ignora_a_los_que_responden(self):
        from gestor_modelos import generar, medidas
        estado = {"modelos": [{"nombre": "Inkling 2 Mini", "trabajando": True}], "sueltos": []}
        with mock.patch.object(generar, "en_uso", lambda: []):
            self.assertTrue(medidas._hay_uso(estado=estado).startswith("hay modelos respondiendo"))
            self.assertEqual(medidas._hay_uso(estado=estado, concurrente=True), "")
            sueltos = {**estado, "sueltos": [{"pid": 9, "puertos": [1]}]}
            self.assertTrue(medidas._hay_uso(estado=sueltos, concurrente=True))   # un suelto sigue bloqueando
        with mock.patch.object(generar, "en_uso", lambda: ["comfyui"]):
            self.assertTrue(medidas._hay_uso(estado=estado, concurrente=True).startswith("hay generación"))

    def test_opcion_en_la_huella(self):
        from gestor_modelos import mantenimiento_app as m
        self.assertEqual(m._opciones_benchmark({"concurrente": True}), {"concurrente": True})
        self.assertEqual(m._opciones_benchmark({"concurrente": False}), {})
        with self.assertRaises(ValueError):
            m._opciones_benchmark({"concurrente": "sí"})
        self.assertNotEqual(m.huella_benchmark("x", "llamacpp", ["ttft"], {"concurrente": True}),
                            m.huella_benchmark("x", "llamacpp", ["ttft"]))


class TestAutopilotoMigracion(unittest.TestCase):
    def test_migracion_hecha_es_correcta_y_sus_planes_obsoletos(self):
        from gestor_modelos import autopiloto, migracion
        objetivo = {"version_contrato": 1, "objetivo": {"tipo": "migracion", "id": migracion.ID}}
        with mock.patch.object(migracion, "estado_ubicaciones", lambda: {i: "nvme" for i in migracion.motores_de()}), \
                mock.patch.object(migracion, "en_curso", lambda: False):
            d = autopiloto.diagnosticar(objetivo)
            self.assertEqual((d["estado"], d["reparable"], d["causa"]), ("correcto", False, None))
            self.assertTrue(autopiloto._migracion_hecha())
        quedan = {i: "nvme" for i in migracion.motores_de()}
        quedan[migracion.motores_de()[0]] = "mac"
        with mock.patch.object(migracion, "estado_ubicaciones", lambda: quedan), \
                mock.patch.object(migracion, "en_curso", lambda: False):
            d = autopiloto.diagnosticar(objetivo)
            self.assertEqual((d["estado"], d["causa"]["codigo"], d["reparable"]), ("faltante", "migracion_pendiente", False))
            self.assertFalse(autopiloto._migracion_hecha())



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMedidaConcurrente(unittest.TestCase):
    """Un alta se puede medir con otro modelo respondiendo, marcada, y se repite en limpio después."""

    def setUp(self):
        from gestor_modelos import alta, rutas, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.alta, self.rutas, self.util = alta, rutas, util
        for ruta in (rutas.OVERRIDES, alta.PENDIENTES):
            if os.path.exists(ruta):
                os.unlink(ruta)
        for nombre, valor in (("comunes", lambda *a: {"id": a[0], "contexto": 8192, "formato": "gguf",
                                                        "pesos_gib": 1.0, "kv_kib_por_token": 1.0}),
                              ("specs_por_motor", lambda *a: {"llamacpp": {"motor": "llamacpp"},
                                                              "mlx-serve": {"motor": "mlx-serve"}}),
                              ("publicar", lambda: None)):
            p = mock.patch.object(alta, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        p = mock.patch.object(alta.hardware, "perfil", lambda: {})
        p.start()
        self.addCleanup(p.stop)

    def falso(self, respuestas, ocupado=None):
        """`respuestas`: motor → (estado, tok/s). Con `ocupado`, solo mide si se pide `concurrente`."""
        llamadas = []

        def probar_spec(spec, ident, max_tokens=256, con_cargados=True, concurrente=False):
            llamadas.append((spec["motor"], concurrente))
            if ocupado and not concurrente:
                return "aplazada", f"hay modelos respondiendo: {ocupado}", None
            estado, tok = respuestas[spec["motor"]]
            detalle = f"{ident}: {tok} tok/s" + (f" (medida con carga concurrente: {ocupado} respondiendo)"
                                                 if ocupado and concurrente else "")
            return estado, detalle, tok
        self.llamadas = llamadas
        return mock.patch.dict(sys.modules, {"motores_prueba": types.SimpleNamespace(probar_spec=probar_spec)})

    def alta_concurrente(self):
        with self.falso({"llamacpp": ("ok", 900.0), "mlx-serve": ("ok", 400.0)}, ocupado="Inkling 2 Mini"):
            r = self.alta.dar_de_alta("org/m", "a" * 40, "/x", "gguf", {}, False, {"licencia": "mit"}, ident="m-1",
                                      concurrente=True)
        return r

    def test_sin_permiso_se_aplaza_y_con_permiso_se_marca_y_queda_remedir(self):
        with self.falso({"llamacpp": ("ok", 900.0), "mlx-serve": ("ok", 400.0)}, ocupado="Inkling 2 Mini"):
            r = self.alta.dar_de_alta("org/m", "a" * 40, "/x", "gguf", {}, False, {}, ident="m-0")
        self.assertEqual(r["estado"], "pendiente")
        r = self.alta_concurrente()
        self.assertEqual(r["estado"], "ok")
        self.assertIn("medida con carga concurrente", r["detalle"])
        entrada = self.util.leer_json(self.rutas.OVERRIDES, {})["m-1"]
        self.assertEqual((entrada["motor_elegido"], entrada["medida_concurrente"]["con"]), ("llamacpp", "Inkling 2 Mini"))
        self.assertEqual(self.util.leer_json(self.alta.PENDIENTES, {})["m-1"]["tipo"], "remedir")

    def test_remedir_en_limpio_actualiza_y_respeta_el_motor_que_eligio_el_usuario(self):
        self.alta_concurrente()
        with self.falso({"llamacpp": ("ok", 900.0)}, ocupado="Inkling 2 Mini"):   # sigue ocupado: se queda pendiente
            self.assertEqual(self.alta.remedir("m-1")["estado"], "pendiente")
        with self.falso({"llamacpp": ("ok", 300.0), "mlx-serve": ("ok", 500.0)}):
            r = self.alta.remedir("m-1")
        self.assertEqual(r["estado"], "ok")
        entrada = self.util.leer_json(self.rutas.OVERRIDES, {})["m-1"]
        self.assertEqual((entrada["motor_elegido"], entrada["tok_s_medido"]), ("mlx-serve", 500.0))
        self.assertNotIn("medida_concurrente", entrada)
        self.assertNotIn("m-1", self.util.leer_json(self.alta.PENDIENTES, {}))
        # Si el usuario cambió el motor después del alta, la medida en limpio no se lo cambia.
        self.alta.quitar_pendiente("m-1")
        over = self.util.leer_json(self.rutas.OVERRIDES, {})
        over["m-1"].update(motor_elegido="llamacpp", medida_concurrente={"motor_elegido_por_medida": "mlx-serve"})
        self.util.guardar_json(self.rutas.OVERRIDES, over)
        with self.falso({"llamacpp": ("ok", 100.0), "mlx-serve": ("ok", 900.0)}):
            self.alta.remedir("m-1")
        self.assertEqual(self.util.leer_json(self.rutas.OVERRIDES, {})["m-1"]["motor_elegido"], "llamacpp")



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestIntegridadOciosa(unittest.TestCase):
    """Sin sha256 en caché el modelo está «correcto, integridad sin verificar»; verificar es opcional y nunca con
    el modelo en uso."""

    def setUp(self):
        import hashlib
        from gestor_modelos import autopiloto, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.ap = autopiloto
        cache = autopiloto._dir("integridad.json")
        if os.path.exists(cache):
            os.unlink(cache)
        self.raiz = tempfile.mkdtemp(prefix="hub-", dir=os.environ["GESTOR_PRUEBA"])
        datos = b"pesos del modelo"
        blobs = os.path.join(self.raiz, "models--org--m", "blobs")
        snap = os.path.join(self.raiz, "models--org--m", "snapshots", "a" * 40)
        os.makedirs(blobs)
        os.makedirs(snap)
        self.blob = os.path.join(blobs, hashlib.sha256(datos).hexdigest())
        with open(self.blob, "wb") as f:
            f.write(datos)
        os.symlink(self.blob, os.path.join(snap, "model.safetensors"))
        self.snap = snap

    def test_sin_cache_correcto_y_verificar_solo_ocioso(self):
        i = self.ap.integridad("m", self.snap)
        self.assertEqual((i["verificada"], i["accion"]["cuando"]), (False, "ocioso"))
        with mock.patch.object(self.ap, "en_uso", lambda ident: "el modelo está cargado o en uso"):
            with self.assertRaises(RuntimeError):
                self.ap.verificar_integridad("m", self.snap)
        with mock.patch.object(self.ap, "en_uso", lambda ident: None):
            r = self.ap.verificar_integridad("m", self.snap)
        self.assertEqual((r["ok"], r["con_referencia"]), (True, 1))
        i = self.ap.integridad("m", self.snap)
        self.assertEqual((i["verificada"], i["ok"], i["accion"]), (True, True, None))
        # Si el archivo cambia, la verificación deja de valer; si no coincide con el blob, es «no coincide».
        with open(self.blob, "ab") as f:
            f.write(b"x")
        self.assertFalse(self.ap.integridad("m", self.snap)["verificada"])
        with mock.patch.object(self.ap, "en_uso", lambda ident: None):
            r = self.ap.verificar_integridad("m", self.snap)
        self.assertEqual((r["ok"], r["distintos"]), (False, ["model.safetensors"]))

    def test_reparar_opcional_bloqueado_en_uso(self):
        diag = {"estado": "correcto", "causa": None, "objetivo": {"tipo": "modelo", "id": "m"}, "error": None,
                "integridad": {"verificada": False, "accion": {"id": "verificar_hash"}}}
        with mock.patch.object(self.ap, "diagnosticar", lambda *a, **k: diag), \
                mock.patch.object(self.ap, "en_uso", lambda ident: "el modelo está cargado o en uso"):
            r = self.ap.reparar({"version_contrato": 1, "objetivo": {"tipo": "modelo", "id": "m"},
                                 "causa_id": "integridad_sin_verificar"})
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("bloqueado", "en_uso"))
        with mock.patch.object(self.ap, "diagnosticar", lambda *a, **k: diag), \
                mock.patch.object(self.ap, "en_uso", lambda ident: None):
            r = self.ap.reparar({"version_contrato": 1, "objetivo": {"tipo": "modelo", "id": "m"},
                                 "causa_id": "integridad_sin_verificar"})
        self.assertEqual((r["estado"], [p["accion"] for p in r["pasos"]]), ("listo", ["verificar_hash"]))



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestLimpiezaSinUso(unittest.TestCase):
    """E2E: el servicio compartido (automático) no bloquea «sin uso»; uno propio sí; y se mueve el repo de HF entero
    cuando solo tiene esa instantánea."""

    def test_repo_entero_y_servicio(self):
        from gestor_modelos import historial, limpieza, rutas, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        hub = tempfile.mkdtemp(prefix="hub-", dir=os.environ["GESTOR_PRUEBA"])
        snap = os.path.join(hub, "models--org--m", "snapshots", "a" * 40)
        os.makedirs(snap)
        os.makedirs(os.path.join(hub, "models--org--m", "blobs"))
        catalogo = {"m": {"ruta": snap, "compartido": {"puerto": 8818, "servicio": "org.ejemplo.modelo.m"},
                          "origen_descarga": {"repo": "org/m", "commit": "a" * 40}},
                    "s": {"ruta": os.path.join(hub, "otro"), "servidor_propio": True,
                          "origen_descarga": {"repo": "org/s", "commit": "b" * 40}}}
        util.guardar_json(rutas.CATALOGO, catalogo)
        util.guardar_json(rutas.OVERRIDES, {"m": {}, "s": {}})
        with mock.patch.object(historial, "consultar", lambda **k: []), \
                mock.patch("gestor_modelos.estado.estado_menu", lambda: {"modelos": []}), \
                mock.patch("gestor_modelos.actualizaciones._hf_de",
                           lambda spec: ("org/x", "a" * 40, spec["ruta"])):
            res = {e["modelo_id"]: e for e in limpieza._sin_uso(1)}
        self.assertTrue(res["m"]["ejecutable_forzado"])
        self.assertEqual(res["m"]["ruta"], os.path.join(hub, "models--org--m"))      # el repo, con sus blobs
        self.assertFalse(res["s"]["ejecutable_forzado"])
        self.assertIn("servicio dedicado", res["s"]["motivo_no_ejecutable"])


if __name__ == "__main__":
    unittest.main()
