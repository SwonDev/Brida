"""El panel DiscoTrabajo agotaba el plazo de la app (un recorrido del volumen de ~10 s con ~1 millón de archivos, y
dos a la vez). `almacenamiento` responde al momento con la caché y la rehace en segundo plano (trabajo); `limpieza
preparar` usa esa lectura y `limpieza ejecutar` decide con el volumen de ahora. Estado aislado (GESTOR_PRUEBA); el
volumen y el recorrido son dobles."""
from __future__ import annotations

import io
import os
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = tempfile.mkdtemp(prefix="gestor-alm-", dir=rutas.NVME_PRUEBAS)
        biblioteca = os.path.join(sandbox, "nvme")   # la biblioteca existe con o sin el volumen del usuario
        os.makedirs(biblioteca)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_almacenamiento_cache", "-v"],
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


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCache(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import almacenamiento, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.a, self.rutas = almacenamiento, rutas
        if os.path.exists(rutas.estado(almacenamiento.CACHE)):
            os.unlink(rutas.estado(almacenamiento.CACHE))
        from gestor_modelos import trabajos
        for t in trabajos.listar():   # sin recálculos pendientes de otra prueba
            if t.get("tipo") == almacenamiento.TIPO and t.get("estado") == "preparado":
                trabajos.actualizar(t["id"], estado="completado")
        self.calculos = 0

        def calcular():
            self.calculos += 1
            return {"version_contrato": 1, "estado": "ok", "error": None, "calculado": f"2026-11-25T18:00:0{self.calculos}",
                    "volumen": {"libre_bytes": 1}, "raiz": almacenamiento.RAIZ, "carpetas": [{"nombre": "x"}],
                    "huggingface": [], "modelos": [], "packs": [], "ollama": [], "huerfanos": [],
                    "propuesta_limpieza": {"elementos": [{"tipo": "carpeta_vacia", "ruta": "/no/existe", "bytes": 0}]},
                    "limites": {}}
        for nombre, valor in (("montado", lambda: True), ("_volumen", lambda: {"libre_bytes": 99}),
                              ("calcular", calcular)):
            p = mock.patch.object(almacenamiento, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        self.lanzados = []

    def leer(self, **kw):
        return self.a.almacenamiento(lanzar=self.lanzados.append, **kw)

    def test_sin_cache_responde_ya_y_lanza_un_solo_recalculo(self):
        r = self.leer()
        self.assertEqual((r["estado"], r["carpetas"], r["volumen"]), ("calculando", [], {"libre_bytes": 99}))
        self.assertIsNone(r["error"])
        jid = r["trabajo"]["job_id"]
        self.assertEqual(self.leer()["trabajo"]["job_id"], jid)                  # el mismo, sin lanzar otro
        self.assertEqual(self.lanzados, [jid])
        self.assertEqual(self.a.ejecutar_trabajo(jid)["estado"], "completado")
        self.assertEqual(self.calculos, 1)
        r = self.leer()
        self.assertEqual((r["estado"], r["trabajo"], r["calculado"], r["cache"]["fresca"]),
                         ("ok", None, "2026-11-25T18:00:01", True))
        self.assertEqual(r["volumen"], {"libre_bytes": 99})                     # el volumen, siempre de ahora
        self.assertNotIn("_t", r)
        from gestor_modelos import app_api
        e = app_api.despachar(["trabajo", "estado", jid, "--json"], io.StringIO(""))
        self.assertEqual((e["tipo"], e["estado"], e["calculado"]), ("almacenamiento", "completado", "2026-11-25T18:00:01"))

    def test_cache_vieja_y_de_otro_volumen(self):
        self.a.guardar_cache(self.a.calcular())
        r = self.leer(max_edad_s=0)
        self.assertEqual((r["estado"], r["carpetas"], r["cache"]["fresca"]), ("actualizando", [{"nombre": "x"}], False))
        self.assertTrue(r["trabajo"]["job_id"])
        with mock.patch.object(self.a, "RAIZ", "/otro/volumen"):
            self.assertEqual(self.leer()["estado"], "calculando")
        # Un recálculo que llega justo detrás de otro no repite el recorrido.
        from gestor_modelos import trabajos
        t = trabajos.registrar(self.a.TIPO, {})
        antes = self.calculos
        self.assertEqual(self.a.ejecutar_trabajo(t["id"])["estado"], "completado")
        self.assertEqual(self.calculos, antes)

    def test_un_recalculo_que_no_arranca_no_se_espera_para_siempre(self):
        r = self.leer()
        jid = r["trabajo"]["job_id"]
        from gestor_modelos import trabajos
        t = trabajos.leer(jid)
        trabajos.actualizar(jid, creado=float(t["creado"]) - self.a.ARRANQUE_MAX_S - 1)
        e = self.a.estado(jid)
        self.assertEqual((e["estado"], e["error"]["codigo"]), ("fallido", "no_arranco"))
        self.assertNotEqual(self.leer()["trabajo"]["job_id"], jid)              # la siguiente lectura lanza otro

    def test_varias_pantallas_a_la_vez_lanzan_un_solo_recalculo(self):
        from gestor_modelos import trabajos
        salida, vistos, registrar = threading.Barrier(4), [], trabajos.registrar

        def despacio(*a, **k):   # deja sitio para que otro mire antes de que este conste
            time.sleep(0.05)
            return registrar(*a, **k)

        def pedir():
            salida.wait()
            vistos.append(self.leer()["trabajo"]["job_id"])
        with mock.patch.object(trabajos, "registrar", despacio):
            hilos = [threading.Thread(target=pedir) for _ in range(4)]
            [h.start() for h in hilos]
            [h.join() for h in hilos]
        self.assertEqual((len(set(vistos)), len(self.lanzados)), (1, 1))

    def test_un_recalculo_colgado_se_corta_y_deja_sitio_a_otro(self):
        from gestor_modelos import trabajos
        jid = self.leer()["trabajo"]["job_id"]
        colgado = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"], start_new_session=True)
        self.addCleanup(colgado.wait)
        self.addCleanup(colgado.kill)
        trabajos.iniciar(jid, pid=colgado.pid)
        trabajos.actualizar(jid, creado=time.time() - 10 * self.a.VIDA_MAX_S)
        self.assertEqual(self.leer()["trabajo"]["job_id"], jid, "mientras diga que avanza se le espera, tarde lo que tarde")
        with mock.patch.object(self.a, "VIDA_MAX_S", -1):
            self.assertNotEqual(self.leer()["trabajo"]["job_id"], jid)
        self.assertEqual(colgado.wait(10), -signal.SIGTERM)

    def test_un_recalculo_que_se_bloquea_acaba_solo(self):
        """El disco puede no contestar nunca, y entonces no atiende a nada: el proceso tiene que acabar por su cuenta."""
        jid = self.leer()["trabajo"]["job_id"]
        acabar = mock.Mock(side_effect=lambda _codigo: self.suelto.set())
        self.suelto = threading.Event()

        def bloqueado():
            self.suelto.wait(10)
            raise OSError("cortado")
        with mock.patch.object(self.a, "VIDA_MAX_S", 0.2), mock.patch.object(self.a.os, "_exit", acabar):
            self.a.ejecutar_trabajo(jid, calcular_fn=bloqueado)
        acabar.assert_called_once_with(1)
        from gestor_modelos import trabajos
        self.assertEqual(trabajos.leer(jid)["estado"], "fallido")

    def test_un_recalculo_lento_que_avanza_no_se_corta(self):
        """Un disco externo con miles de archivos puede pasar del plazo: cortarlo dejaría Almacenamiento sin datos para siempre."""
        jid = self.leer()["trabajo"]["job_id"]
        acabar = mock.Mock()

        def despacio():
            fin = time.monotonic() + 1
            while time.monotonic() < fin:
                sum(range(1000))
            return {"estado": "ok", "calculado": "ahora"}
        with mock.patch.object(self.a, "VIDA_MAX_S", 0.3), mock.patch.object(self.a.os, "_exit", acabar):
            self.assertEqual(self.a.ejecutar_trabajo(jid, calcular_fn=despacio)["estado"], "completado")
        acabar.assert_not_called()

    def test_limpieza_prepara_con_la_cache_y_ejecuta_con_lo_de_ahora(self):
        from gestor_modelos import limpieza
        kw = {"sin_uso": lambda dias: [], "anteriores": lambda: [], "duplicados": lambda: [], "textos": [],
              "descarga_viva": lambda: False}
        with mock.patch.object(self.a, "almacenamiento", lambda **k: {"estado": "actualizando", "calculado": "ayer",
                                                                       "trabajo": {"job_id": "j1"},
                                                                       "propuesta_limpieza": {"elementos": []}}):
            p = limpieza.preparar({"version_contrato": 1}, **kw)
        self.assertEqual(p["almacenamiento"], {"estado": "actualizando", "calculado": "ayer", "trabajo": {"job_id": "j1"}})
        antes = self.calculos
        r = limpieza.ejecutar({"version_contrato": 1, "seleccion": ["0" * 16],
                               "confirmacion": {"confirmado": True, "huella": "x"}}, **kw)
        self.assertEqual(self.calculos, antes + 1)                              # recorrió el volumen al ejecutar
        self.assertEqual(r["estado"], "error")                                  # y el id no estaba: nada que borrar


if __name__ == "__main__":
    unittest.main()
