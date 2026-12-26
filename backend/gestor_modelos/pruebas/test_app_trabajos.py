"""Pruebas del registro de trabajos y las envolturas `modelo` y `descargas`.

Se ejecutan en un subproceso con GESTOR_PRUEBA (registro aislado en una carpeta temporal) y sin red: los motores
`modelo` son dobles inyectados (`ejecutar=`), y las pruebas `descargas` construyen blobs y sidecars falsos en un
directorio temporal. Nada de esto escribe el overrides real, ni descarga, ni invoca modelos-control; el kill
real de la cancelación usa procesos Unix propios y arranca solo en esta prueba.
"""

from __future__ import annotations

import hashlib
import json
import os
import select
import signal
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


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
def exigir_aislado():
    """Fail-closed: sin GESTOR_PRUEBA el registro de trabajos sería el real."""
    from gestor_modelos import rutas

    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_app_trabajos",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("gestor-b45-"),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRegistroDeTrabajos(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import trabajos

        exigir_aislado()
        self.reg = trabajos

    def test_registrar_rechaza_identificador_repetido(self):
        self.reg.registrar("verificar_modelo", {"id": "fijo-1"})
        with self.assertRaises(ValueError):
            self.reg.registrar("verificar_modelo", {"id": "fijo-1"})

    def test_registrar_escribe_json_con_modo_0600(self):
        from gestor_modelos import rutas

        t = self.reg.registrar("verificar_modelo")
        st = os.stat(os.path.join(rutas.estado("trabajos"), f"{t['id']}.json"))
        self.assertEqual(st.st_mode & 0o777, 0o600)

    def test_iniciar_marca_en_curso_con_pid_y_marca(self):
        proc = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
        self.addCleanup(lambda: (proc.kill(), proc.wait()))
        t = self.reg.iniciar(
            self.reg.registrar("probar_pendientes")["id"], pid=proc.pid
        )
        self.assertEqual(t["estado"], "en_curso")
        self.assertEqual(t["pid"], proc.pid)
        self.assertEqual(t["inicio"], self.reg.procesos.inicio(proc.pid))

    def test_vivo_exige_marca_coincidente_y_proceso_real(self):
        proc = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
        self.addCleanup(lambda: (proc.kill(), proc.wait()))
        t = self.reg.iniciar(self.reg.registrar("verificar_modelo")["id"], pid=proc.pid)
        self.assertTrue(self.reg.vivo(self.reg.leer(t["id"])))
        self.reg.actualizar(t["id"], inicio=t["inicio"] + 1)
        self.assertFalse(self.reg.vivo(self.reg.leer(t["id"])))

    def test_cancelar_y_confirmar_proceso_real(self):
        proc = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
        self.addCleanup(lambda: (proc.kill(), proc.wait()))
        t = self.reg.iniciar(self.reg.registrar("verificar_modelo")["id"], pid=proc.pid)
        t = self.reg.cancelar(t["id"])
        self.assertEqual(t["estado"], "cancelando")
        # Barrera determinista: esperar a que el hijo termine (y se recoja) antes de confirmar.
        self.assertEqual(proc.wait(timeout=10), -signal.SIGTERM)
        t = self.reg.confirmar_cancelacion(t["id"], esperar=10)
        self.assertEqual(t["estado"], "cancelado")
        self.assertFalse(self.reg.vivo(t))

    def test_confirmar_no_cuenta_como_vivo_un_zombi(self):
        """Regresión: un hijo terminado y sin recoger no deja el trabajo en «cancelando» para siempre."""
        proc = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
        self.addCleanup(lambda: (proc.kill(), proc.wait()))
        t = self.reg.iniciar(self.reg.registrar("verificar_modelo")["id"], pid=proc.pid)
        # kqueue se registra ANTES de señalar: la salida se observa sin carrera y sin recoger al hijo.
        kq = select.kqueue()
        self.addCleanup(kq.close)
        kq.control(
            [select.kevent(proc.pid, select.KQ_FILTER_PROC,
                           select.KQ_EV_ADD | select.KQ_EV_ONESHOT, select.KQ_NOTE_EXIT)],
            0,
        )
        t = self.reg.cancelar(t["id"])
        self.assertEqual(t["estado"], "cancelando")
        self.assertTrue(kq.control(None, 1, 10), "el hijo no terminó tras SIGTERM")
        self.assertFalse(self.reg.vivo(self.reg.leer(t["id"])))
        t = self.reg.confirmar_cancelacion(t["id"])
        self.assertEqual(t["estado"], "cancelado")

    def test_cancelar_sin_proceso_declara_cancelado_y_idempotente(self):
        t = self.reg.registrar("verificar_modelo")
        t = self.reg.cancelar(t["id"])
        self.assertEqual(t["estado"], "cancelado")
        self.assertIsNone(self.reg.cancelar(t["id"]))

    def test_cancelar_terminal_devuelve_none(self):
        t = self.reg.registrar("verificar_modelo")
        self.reg.cancelar(t["id"])
        self.assertIsNone(self.reg.cancelar(t["id"]))

    def test_cancelar_senaliza_lider_con_killpg_y_no_lider_con_kill(self):
        """killpg solo si el pid es líder; si no, kill directo (antes: ESRCH y «cancelando» eternal)."""
        from gestor_modelos import trabajos

        for pgid, esperado in ((4242, "killpg"), (9999, "kill")):
            with self.subTest(es_lider=pgid == 4242):
                t = self.reg.registrar("verificar_modelo")
                self.reg.iniciar(t["id"], pid=4242, inicio=777)
                with (
                    mock.patch.object(trabajos, "vivo", return_value=True),
                    mock.patch.object(trabajos.os, "getpgid", return_value=pgid),
                    mock.patch.object(trabajos.os, "killpg") as kpg,
                    mock.patch.object(trabajos.os, "kill") as matar,
                ):
                    sal = self.reg.cancelar(t["id"])
                    self.assertEqual(sal["estado"], "cancelando")
                    if esperado == "killpg":
                        kpg.assert_called_once_with(4242, signal.SIGTERM)
                        matar.assert_not_called()
                    else:
                        matar.assert_called_once_with(4242, signal.SIGTERM)
                        kpg.assert_not_called()


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAccionPreparada(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import trabajos

        exigir_aislado()
        self.trabajos = trabajos

    def test_acciones_preparadas_no_ejecutan_nada(self):
        r2 = self.trabajos.accion_preparada("cargar", {"ident": "inkling-2-mini"})
        self.assertEqual(r2["estado"], "preparado")
        self.assertEqual(r2["propagacion_remota"], False)
        self.assertEqual(r2["requiere_confirmacion"], True)
        self.assertTrue(r2["efectos"])
        self.assertIsNone(r2["error"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestArchivosB5(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import trabajos

        exigir_aislado()
        self.trabajos = trabajos

    def _hf_temp(self):
        tmp = tempfile.mkdtemp(prefix="gestor-b45-hf-", dir=rutas.NVME_PRUEBAS)
        carpeta = os.path.join(tmp, "models--org--modelo")
        os.makedirs(os.path.join(carpeta, "blobs"))
        return tmp, carpeta

    def test_rangos_bytes_hechos_sidecar(self):
        tmp, carpeta = self._hf_temp()
        tam = 200 * 1024**2
        sha = hashlib.sha256(b"x").hexdigest()
        sidecar = {
            "repo": "org/modelo",
            "commit": "a" * 40,
            "ruta": "pesos.gguf",
            "tam": tam,
            "sha256": sha,
            "trozo": 64 * 1024**2,
            "hechos": [0],
        }
        with open(os.path.join(carpeta, "blobs", sha + ".parcial.json"), "w") as f:
            json.dump(sidecar, f)
        t = {
            "id": "t1",
            "estado": "descargando",
            "entrada": {"origen": "hf", "repo": "org/modelo"},
            "bytes_hechos": 0,
            "bytes_total": tam,
        }
        plan = {
            "origen": "hf",
            "repo": "org/modelo",
            "archivos_info": [{"ruta": "pesos.gguf", "tam": tam, "sha256": sha}],
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(t, plan, cache_dir=tmp)
        self.assertEqual(archivo["nombre"], "pesos.gguf")
        self.assertEqual(archivo["bytes_total"], tam)
        self.assertEqual(archivo["bytes_hechos"], 64 * 1024**2)
        self.assertEqual(archivo["sha256_esperado"], sha)
        self.assertEqual(archivo["transferencia"], "rangos")
        self.assertEqual(archivo["trozo_bytes"], 64 * 1024**2)
        self.assertTrue(archivo["reanudable"])
        self.assertFalse(archivo["sha256_verificado"])

    def test_hf_pequeno_xet_no_reanudable(self):
        tmp, _ = self._hf_temp()
        plan = {
            "origen": "hf",
            "repo": "org/modelo",
            "archivos_info": [{"ruta": "config.json", "tam": 5_000_000, "sha256": ""}],
        }
        t = {
            "id": "t1",
            "estado": "descargando",
            "entrada": {"origen": "hf", "repo": "org/modelo"},
            "bytes_hechos": 0,
            "bytes_total": 5_000_000,
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(t, plan, cache_dir=tmp)
        self.assertEqual(archivo["transferencia"], "xet")
        self.assertFalse(archivo["reanudable"])
        self.assertIsNone(archivo["trozo_bytes"])

    def test_civitai_part_y_verificacion_tras_hecho(self):
        tmp = tempfile.mkdtemp(prefix="gestor-b45-cv-", dir=rutas.NVME_PRUEBAS)
        destino = os.path.join(tmp, "imagen.safetensors")
        tam = 100 * 1024
        with open(destino + ".part", "wb") as f:
            f.write(b"x" * (tam // 2))
        sha = hashlib.sha256(b"x" * (tam // 2)).hexdigest()
        t = {
            "id": "t2",
            "estado": "descargando",
            "entrada": {"origen": "civitai", "version": 9},
            "bytes_hechos": 0,
            "bytes_total": tam,
        }
        plan = {
            "origen": "civitai",
            "version": 9,
            "nombre": "modelo-imagen",
            "bytes": tam,
            "destino": destino,
            "archivo": {"name": "modelo-imagen.safetensors", "sha256": sha},
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(t, plan, cache_dir=tmp)
        self.assertEqual(archivo["transferencia"], "civitai-range")
        self.assertEqual(archivo["bytes_hechos"], tam // 2)
        self.assertTrue(archivo["reanudable"])
        self.assertFalse(archivo["sha256_verificado"])
        t_hecho = {**t, "estado": "hecho"}
        (archivo,) = self.trabajos.archivos_de_trabajo(t_hecho, plan, cache_dir=tmp)
        self.assertTrue(archivo["sha256_verificado"])

    def test_blob_completo_verificado_o_no(self):
        tmp, carpeta = self._hf_temp()
        expect = b"contenido completo"
        sha = hashlib.sha256(expect).hexdigest()
        with open(os.path.join(carpeta, "blobs", sha), "wb") as f:
            f.write(expect)
        tam = len(expect)
        t = {
            "id": "t3",
            "estado": "descargando",
            "entrada": {"origen": "hf", "repo": "org/modelo"},
            "bytes_hechos": 0,
            "bytes_total": tam,
        }
        plan = {
            "origen": "hf",
            "repo": "org/modelo",
            "archivos_info": [{"ruta": "pesos.gguf", "tam": tam, "sha256": sha}],
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(t, plan, cache_dir=tmp)
        self.assertTrue(archivo["sha256_verificado"])
        with open(os.path.join(carpeta, "blobs", sha), "wb") as f:
            f.write(b"otro contenido")
        plan_malo = {
            **plan,
            "archivos_info": [
                {"ruta": "pesos.gguf", "tam": len(b"otro contenido"), "sha256": sha}
            ],
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(t, plan_malo, cache_dir=tmp)
        self.assertFalse(archivo["sha256_verificado"])

    def test_hecho_sin_sha_no_verifica_pero_con_sha_lo_hace(self):
        tmp, carpeta = self._hf_temp()
        tam = 64 * 1024
        t_hecho_sin_sha = {
            "id": "t4",
            "estado": "hecho",
            "entrada": {"origen": "hf", "repo": "org/modelo"},
            "bytes_hechos": 0,
            "bytes_total": tam,
        }
        plan_sin_sha = {
            "origen": "hf",
            "repo": "org/modelo",
            "archivos_info": [{"ruta": "pesos.gguf", "tam": tam, "sha256": ""}],
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(
            t_hecho_sin_sha, plan_sin_sha, cache_dir=tmp
        )
        self.assertFalse(archivo["sha256_verificado"])
        sha = hashlib.sha256(b"x").hexdigest()
        plan_con_sha = {
            "origen": "hf",
            "repo": "org/modelo",
            "archivos_info": [{"ruta": "pesos.gguf", "tam": tam, "sha256": sha}],
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(
            t_hecho_sin_sha, plan_con_sha, cache_dir=tmp
        )
        self.assertTrue(archivo["sha256_verificado"])

    def test_progreso_totales(self):
        tmp, carpeta = self._hf_temp()
        tam = 150 * 1024**2
        sha = hashlib.sha256(b"x").hexdigest()
        with open(os.path.join(carpeta, "blobs", sha + ".parcial.json"), "w") as f:
            json.dump(
                {
                    "repo": "org/modelo",
                    "commit": "a" * 40,
                    "ruta": "pesos.gguf",
                    "tam": tam,
                    "sha256": sha,
                    "trozo": 64 * 1024**2,
                    "hechos": [0],
                },
                f,
            )
        t = {
            "id": "t5",
            "estado": "descargando",
            "entrada": {"origen": "hf", "repo": "org/modelo"},
            "bytes_hechos": 0,
            "bytes_total": tam,
        }
        plan = {
            "origen": "hf",
            "repo": "org/modelo",
            "archivos_info": [{"ruta": "pesos.gguf", "tam": tam, "sha256": sha}],
        }
        resumen = self.trabajos.progreso(t, plan, cache_dir=tmp)
        self.assertEqual(resumen["bytes_total"], tam)
        self.assertEqual(resumen["bytes_hechos"], 64 * 1024**2)
        self.assertEqual(resumen["archivos_totales"], 1)
        self.assertFalse(resumen["archivos_verificados"])

    def test_sin_plan_descubre_los_sidecars(self):
        tmp, carpeta = self._hf_temp()
        tam = 150 * 1024**2
        sha = hashlib.sha256(b"x").hexdigest()
        with open(os.path.join(carpeta, "blobs", sha + ".parcial.json"), "w") as f:
            json.dump(
                {
                    "repo": "org/modelo",
                    "commit": "a" * 40,
                    "ruta": "pesos.gguf",
                    "tam": tam,
                    "sha256": sha,
                    "trozo": 64 * 1024**2,
                    "hechos": [0],
                },
                f,
            )
        t = {
            "id": "t6",
            "estado": "descargando",
            "entrada": {"origen": "hf", "repo": "org/modelo"},
            "bytes_hechos": 0,
            "bytes_total": tam,
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(t, None, cache_dir=tmp)
        self.assertEqual(archivo["nombre"], "pesos.gguf")
        self.assertEqual(archivo["transferencia"], "rangos")

    def test_origen_desconocido_informa_sin_inventar(self):
        t = {
            "id": "t7",
            "estado": "hecho",
            "entrada": {"origen": "local", "repo": "org/modelo", "ruta": "/x"},
            "bytes_hechos": 0,
            "bytes_total": None,
        }
        (archivo,) = self.trabajos.archivos_de_trabajo(t)
        self.assertIsNone(archivo["nombre"])
        self.assertIsNone(archivo["transferencia"])


if __name__ == "__main__":
    unittest.main()
