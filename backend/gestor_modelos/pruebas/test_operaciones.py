"""Historial unificado de operaciones, en el estado aislado. Sin prompts; «Deshacer» solo cuando el backend lo declara (ajuste
con valor anterior vigente y migración al almacenamiento); los ajustes se registran con su valor anterior al aplicarse."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402


from gestor_modelos import firmas, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_operaciones", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-s94-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHistorial(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import operaciones, rutas, trabajos
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.op, self.rutas, self.tm = operaciones, rutas, trabajos
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        for n in (operaciones.REGISTRO, "medidas.jsonl", "pruebas.jsonl"):
            if os.path.exists(rutas.estado(n)):
                os.unlink(rutas.estado(n))

    def test_generacion_sin_prompt_y_con_su_trabajo(self):
        t = self.tm.registrar("generar", {"receta": {"tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui",
                                                     "prompt": "texto-secreto-del-usuario", "negativo": "otro-secreto",
                                                     "plantilla": {"id": "sdxl-txt2img"}, "modelo": {"id": "m.safetensors"}},
                                          "salidas": [{"ruta": "/x.png"}], "metricas": {"duracion_s": 3.5}})
        self.tm.actualizar(t["id"], estado="completado")
        h = self.op.historial()
        e = next(x for x in h["entradas"] if x["job_id"] == t["id"])
        self.assertEqual((e["tipo"], e["resultado"], e["objeto"]), ("generacion", "completado", "m.safetensors"))
        self.assertNotIn("secreto", json.dumps(h, ensure_ascii=False))
        self.assertIsNone(e["reversible"])

    def test_ajuste_registrado_y_reversible_solo_si_sigue_vigente(self):
        self.op.registrar_ajuste("contexto", {"ident": "modelo-x", "tokens": "65536"}, "32768")
        with mock.patch.object(self.op, "valor_actual", lambda n, i: "65536"):
            e = next(x for x in self.op.historial()["entradas"] if x["fuente"] == "ajuste")
        self.assertEqual((e["tipo"], e["resultado"], e["detalle"]), ("cambio_contexto", "aplicado", "32768 → 65536"))
        self.assertEqual(e["reversible"]["argumentos"], ["contexto", "modelo-x", "32768"])
        with mock.patch.object(self.op, "valor_actual", lambda n, i: "131072"):   # alguien lo cambió después
            e = next(x for x in self.op.historial()["entradas"] if x["fuente"] == "ajuste")
        self.assertIsNone(e["reversible"])
        self.op.registrar_ajuste("motor", {"ident": "modelo-x", "motor": "mlx"}, None)  # anterior desconocido
        with mock.patch.object(self.op, "valor_actual", lambda n, i: "mlx"):
            e = next(x for x in self.op.historial()["entradas"] if x["tipo"] == "cambio_motor")
        self.assertIsNone(e["reversible"])
        self.assertEqual(oct(os.stat(self.rutas.estado(self.op.REGISTRO)).st_mode & 0o777), "0o600")

    def test_accion_ajuste_guarda_el_valor_anterior(self):
        from gestor_modelos import ejecutar_plan
        prep = ejecutar_plan.accion_ajuste("contexto", {"ident": "modelo-y", "tokens": "65536"})
        conf = _firma_clave.confirmacion(firmas, self.clave, "ajuste.contexto", prep["confirmacion"]["huella"])
        with mock.patch.object(self.op, "valor_actual", lambda n, i: "32768"):
            sal = ejecutar_plan.accion_ajuste("contexto", {"ident": "modelo-y", "tokens": "65536"}, confirmacion=conf,
                                              ejecutar=lambda argv: {"aplicado": True, "salida": []})
        self.assertEqual(sal["estado"], "aplicado")
        fila = json.loads(open(self.rutas.estado(self.op.REGISTRO)).read().splitlines()[-1])
        self.assertEqual((fila["accion"], fila["ident"], fila["valor"], fila["anterior"]),
                         ("contexto", "modelo-y", {"tokens": "65536"}, "32768"))

    def test_cada_ajuste_se_prepara_desde_la_app_y_dice_que_habia(self):
        from gestor_modelos import app_api, estado_sistema
        catalogo = {"modelo-y": {"contexto": 32768, "razonamiento_defecto": "low", "razonamiento_forzar": True},
                    "modelo-z": {"contexto": 4096}}
        casos = (("contexto", "modelo-y", "65536", "32768"), ("razonamiento", "modelo-y", "high", "low"),
                 ("imponer", "modelo-y", "off", "on"), ("razonamiento", "modelo-z", "high", "auto"),
                 ("imponer", "modelo-z", "on", "off"), ("imponer", "no-existe", "on", None))
        with mock.patch.object(estado_sistema, "_catalogo", return_value=catalogo):
            for ajuste, modelo, nuevo, vigente in casos:
                with self.subTest(ajuste=ajuste, modelo=modelo):
                    sal = app_api._despachar_b8(["ajuste", ajuste, modelo, nuevo, "--json"])
                    self.assertIsNone(sal["error"])
                    self.assertEqual(sal["cambio"], {"actual": vigente, "propuesto": nuevo})

    def test_ajuste_nuevo_sin_texto_de_efecto_no_aborta(self):
        from gestor_modelos import ejecutar_plan
        with mock.patch.dict(ejecutar_plan.AJUSTES, {"nuevo": (("valor", r"[a-z]+"),)}), \
                mock.patch.dict(self.op.TITULOS_AJUSTE, {"nuevo": "Ajuste"}):
            preparado = ejecutar_plan.accion_ajuste("nuevo", {"valor": "activo"})
        self.assertEqual(preparado["estado"], "preparado")
        self.assertEqual(len(preparado["efectos"]), 1)

    def test_historial_sin_resultado_traduce_el_titulo(self):
        from gestor_modelos import estado_sistema
        entrada = {"id": "300", "tipo": "cambio_contexto", "titulo": "Cambio de contexto",
                   "fecha": "2026-12-24T06:00:00Z", "fuente": "ajuste", "objeto": "modelo-x"}
        for codigo, esperado in (("en", "Context change"), ("zh-Hans", "更改上下文")):
            with self.subTest(codigo), mock.patch.object(self.op, "historial", return_value={"entradas": [entrada]}), \
                    mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}):
                filas = [x for x in estado_sistema._fuentes_actividad_locales() if x["id"] == "300"]
            self.assertEqual([x["resumen"] for x in filas], [esperado])

    def test_un_fallo_del_autopiloto_dice_que_modelo_y_deja_de_avisar_cuando_sale_bien(self):
        from gestor_modelos import estado_sistema
        fallida = {"id": "1", "tipo": "autopiloto", "objeto": "modelo-x", "resultado": "fallido",
                   "fecha": "2026-11-24T06:00:00Z", "titulo": "Autopiloto: modelo", "detalle": "no cabe en memoria."}
        buena = {**fallida, "id": "2", "resultado": "completado", "fecha": "2026-11-24T07:00:00Z", "detalle": None}
        for entradas, severidad in (([fallida], "error"), ([buena, fallida], "info")):
            with self.subTest(severidad), mock.patch.object(self.op, "historial", return_value={"entradas": entradas}), \
                    mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}):
                filas = [x for x in estado_sistema._fuentes_actividad_locales() if x["id"] == "1"]
            self.assertEqual([x["severidad"] for x in filas], [severidad])
            self.assertIn("Brida no pudo preparar", filas[0]["resumen"])
            self.assertTrue(filas[0]["resumen"].endswith("no cabe en memoria"), filas[0]["resumen"])

    def test_migracion_reversible_y_medidas_sin_duplicar(self):
        from gestor_modelos import motores
        t = self.tm.registrar("autopiloto", {"modo": "migrar", "objetivo": {"tipo": "migracion", "id": "runtimes-a-nvme"},
                                             "huella": "sha256:abc", "origenes_conservados": {"comfyui": "/x.antes"}})
        self.tm.actualizar(t["id"], estado="completado")
        with parches_motores.parchear(motores, "en_nvme", lambda i: True):
            e = next(x for x in self.op.historial()["entradas"] if x["job_id"] == t["id"])
        self.assertEqual(e["tipo"], "migracion")
        self.assertEqual(e["reversible"]["verbo"], "autopiloto revertir")
        self.assertEqual(e["reversible"]["entrada"]["confirmacion"], {"confirmado": False, "huella": "sha256:abc"})
        with parches_motores.parchear(motores, "en_nvme", lambda i: False):                # ya revertida
            e = next(x for x in self.op.historial()["entradas"] if x["job_id"] == t["id"])
        self.assertIsNone(e["reversible"])
        with open(self.rutas.estado("medidas.jsonl"), "w") as f:
            f.write(json.dumps({"fecha": "2026-11-27 11:50:44", "tipo": "benchmark", "modelo": "m", "estado": "ok",
                                "prompt": "secreto"}) + "\n")
            f.write(json.dumps({"fecha": "2026-11-24 07:00:00", "tipo": "ejecucion", "job_id": "j1", "modelo": "m"}) + "\n")
        h = self.op.historial(tipo="benchmark")
        self.assertEqual([x["fuente"] for x in h["entradas"]], ["medidas"])          # la del trabajo no se duplica
        self.assertNotIn("secreto", json.dumps(h))

    def test_filtros_y_errores(self):
        for argv in (["historial-operaciones", "--json", "--tipo", "inventado"],
                     ["historial-operaciones", "--json", "--limite", "0"],
                     ["historial-operaciones", "--json", "--limite", "x"],
                     ["historial-operaciones", "--json", "--otra", "1"]):
            self.assertEqual(self.op.desde_argv(argv)["error"]["codigo"], "entrada", argv)
        from gestor_modelos import app_api
        sal = app_api.despachar(["historial-operaciones", "--json", "--resultado", "fallido", "--limite", "5"])
        self.assertIsNone(sal["error"])
        self.assertTrue(all(e["resultado"] == "fallido" for e in sal["entradas"]))
        self.assertEqual(set(sal), {"version_contrato", "capturado", "entradas", "fuentes", "truncado", "error"})


if __name__ == "__main__":
    unittest.main()
