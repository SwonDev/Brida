"""PS-LATIN1-01: la tabla de procesos con bytes no UTF-8 no rompe a ningún consumidor.

Una orden de proceso con un byte Latin-1 (0xE1) hacía caer la lectura de `ps` con text=True. Aquí se sustituye la
salida de cada `ps` por bytes con 0xE1 y se ejercita cada consumidor. Los que comparan rutas deben seguir casando
byte a byte; los que cuentan o muestran no deben fallar.
"""
from __future__ import annotations

import importlib
import os
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import tabla_procesos  # noqa: E402

_REAL_RUN = subprocess.run


def _con_ps(salida: bytes, plazos: list | None = None, argvs: list | None = None):
    """Cada llamada a `ps` devuelve `salida`; el resto de órdenes siguen siendo reales. Como `subprocess`, en modo
    texto (text/encoding) decodifica en estricto: así un consumidor con text=True falla igual que en producción.
    `plazos`, si se pasa, recibe el `timeout` de cada llamada a `ps`; `argvs`, la orden completa de cada una."""
    def falso(args, *a, **kw):
        if args and os.path.basename(str(args[0])) == "ps":
            if plazos is not None:
                plazos.append(kw.get("timeout"))
            if argvs is not None:
                argvs.append(list(args))
            if kw.get("text") or kw.get("universal_newlines") or kw.get("encoding"):
                out = salida.decode(kw.get("encoding") or "utf-8", kw.get("errors") or "strict")
            else:
                out = salida
            return subprocess.CompletedProcess(args, 0, stdout=out, stderr=b"")
        return _REAL_RUN(args, *a, **kw)
    return mock.patch.object(subprocess, "run", falso)


class TestLectorUnico(unittest.TestCase):
    def test_exacta_conserva_el_byte_y_visible_lo_sustituye(self):
        with _con_ps(b"1 a\xe1b\n"):
            exacta = tabla_procesos.salida_ps(["ps", "-axo", "pid=,command="], exacta=True)
            visible = tabla_procesos.salida_ps(["ps", "-axo", "pid=,command="])
        self.assertIn("\udce1", exacta)                      # surrogateescape: el byte sigue ahí
        self.assertIn("�", visible)                     # replace: para mostrar
        self.assertEqual(tabla_procesos.visible(exacta), visible)
        self.assertEqual(tabla_procesos.visible("ruta/\udce1"), "ruta/�")


class TestPlazo(unittest.TestCase):
    def test_todo_listado_lleva_plazo(self):
        """Toda lectura de la tabla lleva plazo. Los consumidores lo heredan por el mismo lector."""
        plazos: list = []
        salida = b"1 1\n10 1\n11 10\n"
        with _con_ps(salida, plazos):
            tabla_procesos.salida_ps(["ps", "-axo", "pid=,command="])
        self.assertTrue(plazos)
        self.assertTrue(all(p is not None and 0 < p <= tabla_procesos.PLAZO_S for p in plazos), plazos)

    def test_plazo_vencido_lanza_y_no_devuelve_vacio(self):
        """Un `ps` que vence no se convierte en salida vacía: el llamador debe ver la excepción (no creer que no hay
        procesos en uso)."""
        def vencido(args, *a, **kw):
            if args and os.path.basename(str(args[0])) == "ps":
                raise subprocess.TimeoutExpired(args, kw.get("timeout"))
            return _REAL_RUN(args, *a, **kw)
        from gestor_modelos import procesos
        with mock.patch.object(subprocess, "run", vencido):
            with self.assertRaises(subprocess.TimeoutExpired):
                tabla_procesos.salida_ps(["ps", "-axo", "pid=,command="])
            # El parentesco sale del núcleo, y los patrones, si `ps` no contesta, también.
            self.assertIn(os.getpid(), procesos.descendientes(os.getpid()))
            self.assertIn(str(os.getpid()), tabla_procesos.pids_de_patrones("."))


class TestLecturaPorPid(unittest.TestCase):
    """`ps -p` (un PID o una lista) pasa por el mismo lector: un nombre de proceso con byte Latin-1 no debe romper a
    ningún llamador ni perder la ruta para la comparación exacta."""

    def test_salida_por_p_conserva_el_byte_y_pide_el_pid(self):
        argvs: list = []
        with _con_ps(b"/opt/rt-\xe1/llama-server -m x\n", argvs=argvs):
            exacta = tabla_procesos.salida_ps_pid(4242, exacta=True)
            visible = tabla_procesos.salida_ps_pid(4242)
        self.assertEqual(argvs[0][-2:], ["-p", "4242"])
        self.assertIn("\udce1", exacta)
        self.assertIn("�", visible)
        self.assertEqual(tabla_procesos.visible(exacta), visible)

    def test_lista_de_pids_y_pid_no_entero(self):
        argvs: list = []
        with _con_ps(b"4 7\n", argvs=argvs):
            tabla_procesos.salida_ps_pid([4, 5], ("pid=", "pgid="))
        self.assertEqual(argvs[0][-2:], ["-p", "4,5"])
        self.assertEqual(argvs[0][1:-2], ["-o", "pid=", "-o", "pgid="])
        with self.assertRaises(ValueError):
            tabla_procesos.salida_ps_pid(["4; rm"])

    def test_orden_de_un_pid_con_byte_latin1_no_se_vacia(self):
        """Antes, `text=True` lanzaba UnicodeDecodeError dentro de `orden_de`, que lo tragaba y devolvía "" (el
        llamador lo leía como «sin orden» y no revalidaba el PID)."""
        from gestor_modelos import procesos
        with _con_ps(b"/opt/rt-\xe1/llama-server -m x\n"):
            orden = procesos.orden_de(4242)
        self.assertIn("llama-server", orden)
        self.assertIn("�", orden)

    def test_grupo_por_libproc_no_decodifica_argv_ajeno(self):
        """HEAD 1134933 obtiene grupos con libproc; no debe depender de decodificar la tabla `ps`."""
        from gestor_modelos import guarda_pruebas
        with mock.patch.object(guarda_pruebas, "procesos_bsd", return_value={4242: (17, 77, 0)}) as procesos:
            self.assertEqual(guarda_pruebas._pgid_de([4242]), {4242: 77})
        procesos.assert_called_once_with([4242])

    def test_linea_de_proceso_no_pierde_la_orden_con_byte_latin1(self):
        from gestor_modelos import servidor_motor_control as smc
        with _con_ps(b"/opt/rt-\xe1/motor --puerto 9\n"):
            linea = smc._linea_de_proceso(4242)
        self.assertIn("--puerto 9", linea)


class TestPlazoEnDemonios(unittest.TestCase):
    def test_vigia_sin_ppid_a_tiempo_no_se_cierra(self):
        """Antes, `ps -o ppid=` no tenía plazo y podía colgar el lanzador. Ahora, al vencer, el vigía se salta
        (no se cierra lo que no se puede confirmar como huérfano) y el lanzador sigue."""
        from gestor_modelos import lanzador_megakernel as lz

        def falso(args, *a, **kw):
            if args and os.path.basename(str(args[0])) == "ps":
                raise subprocess.TimeoutExpired(args, kw.get("timeout"))
            return _REAL_RUN(args, *a, **kw)

        with mock.patch.object(subprocess, "run", falso), mock.patch.object(lz.os, "kill") as matar, \
             mock.patch.object(lz.time, "sleep"):
            lz.retirar_huerfanos()
        matar.assert_not_called()


class TestConsumidoresConBytesNoUtf8(unittest.TestCase):
    def test_lanzador_megakernel_ve_el_servidor_pese_al_byte(self):
        lz = importlib.import_module("gestor_modelos.lanzador_megakernel")
        salida = b"1 /sbin/launchd\xe1\n4242 llama-server -m /modelos/\xe1/m.gguf\n"
        with _con_ps(salida):
            self.assertEqual(lz.otros_servidores(), ["pid 4242: llama-server"])

    def test_migracion_compara_la_ruta_byte_a_byte(self):
        from gestor_modelos import migracion
        # Una ruta de origen con un byte no UTF-8 (tal como la devuelve os.fsdecode) debe casar con la orden de ps.
        raiz = os.fsdecode(b"/tmp/ps-latin1-tst/runtimes-\xe1")
        salida = os.fsencode(f"4242 python {raiz}/1.0/bin/python") + b"\n" + b"1 launchd\xe1\n"
        with _con_ps(salida):
            res = migracion.procesos_con([raiz])
        self.assertEqual(len(res), 1, res)
        self.assertTrue(res[0].startswith("4242"), res)
        self.assertIn("�", res[0])                       # lo que se devuelve ya es apto para mostrar
        res[0].encode("utf-8")                                # sin surrogates: no rompe al imprimirlo

    def test_aceleracion_encuentra_comfyui_en_ruta_no_utf8(self):
        from gestor_modelos import aceleracion_applesilicon as ac
        raiz = os.path.realpath(os.fsdecode(b"/tmp/ps-latin1-tst/rt-\xe1"))
        salida = os.fsencode(f"5151 python {raiz}/ComfyUI/main.py --listen") + b"\n" + b"9 otro\xe1 main.py\n"
        with _con_ps(salida):
            self.assertEqual(ac._proceso_comfyui_vivo(raiz), 5151)

    def test_comparativa_suma_el_grupo_con_byte_latin1(self):
        from gestor_modelos import comparativa_motores
        salida = b"100 100 2097152\n101 100 1048576\n999 \xe1 77\n"
        with _con_ps(salida):
            self.assertEqual(comparativa_motores.rss_gib(100), 3.0)

    def test_procesos_desciende_el_arbol_con_byte_latin1(self):
        from gestor_modelos import procesos
        tabla = {10: (1, 10, 0), 11: (10, 10, 0), 12: (11, 10, 0), 13: (1, 13, 0)}
        with mock.patch.object(procesos, "procesos_bsd", lambda: tabla):
            self.assertEqual(procesos.descendientes(10), {10, 11, 12})
            self.assertEqual(procesos.descendientes(99), set(), "ya no está")
        with mock.patch.object(procesos, "procesos_bsd", lambda: {}), self.assertRaises(OSError):
            procesos.descendientes(10)

    def test_pruebas_pesadas_lee_la_tabla_con_byte_latin1(self):
        from gestor_modelos import pruebas_pesadas as pp
        salida = b"300 1 0:01.00 /bin/\xe1x --flag\n301 300 0:02.50 ls\n"
        with _con_ps(salida):
            filas = pp._ps()
        self.assertEqual([(f[0], f[1], f[2]) for f in filas], [(300, 1, 1.0), (301, 300, 2.5)])

    def test_versiones_en_uso_casa_la_raiz_no_utf8(self):
        from gestor_modelos import motores
        base = os.fsdecode(b"/tmp/ps-latin1-tst/motor-\xe1")
        salida = os.fsencode(f"4000 {base}/1.2.0/bin/omlx serve") + b"\n" + b"4001 /bin/\xe1\n"
        with _con_ps(salida):
            self.assertEqual(motores._versiones_en_uso(base), {"1.2.0"})


if __name__ == "__main__":
    unittest.main()
