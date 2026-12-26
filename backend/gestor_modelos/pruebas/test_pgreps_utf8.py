"""Las búsquedas de procesos son robustas ante argumentos ajenos que no son UTF-8.

`pgrep -f` aborta con «illegal byte sequence» (rc 3, sin salida) al tropezar con una línea de órdenes ajena con
bytes que no son UTF-8: `pids_mtplx`, `pids_sushi` y, con ellos, `otros_llama_servers` se quedaban sin servidores
vistos. Las búsquedas por patrón pasan ahora por `tabla_procesos.pids_de_patrones` (tabla `ps` leída por el lector
único + regex de Python) y el resto de lecturas (`pgrep -x/-P/-g`, `lsof -t`, `ps` por PID) por `salida_ps`: una
sola decodificación, con plazo, y `exacta=True` donde se comparan rutas. Dos frentes: procesos falsos reales con
bytes Latin-1 en argv (punta a punta, sin mocks de lectura) y salidas falsas con bytes no UTF-8 para cada
consumidor (estilo PS-LATIN1-01), con casos negativos y plazos.
"""
from __future__ import annotations

import importlib
import os
import signal
import subprocess
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import tabla_procesos  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

_REAL_RUN = subprocess.run


def _cargar_script(nombre: str, modulo: str):
    """Carga un programa de `bin/` como módulo sin ejecutar su `main` (su bloque `__main__` no corre al importar)."""
    from importlib.machinery import SourceFileLoader
    from importlib.util import module_from_spec, spec_from_loader
    cargador = SourceFileLoader(modulo, str(Path(entorno.binarios(LIB)) / nombre))
    especificacion = spec_from_loader(modulo, cargador)
    mod = module_from_spec(especificacion)
    cargador.exec_module(mod)
    return mod


def _falso_run(respuestas: dict, plazos: list | None = None):
    """`respuestas`: basename del ejecutable → bytes, o callable(args) → bytes. Las órdenes no listadas siguen
    siendo reales. Como `subprocess`, en modo texto decodifica en estricto: un consumidor con decodificación propia
    y `text=True` falla igual que en producción. `plazos`, si se pasa, recibe `(ejecutable, timeout)` de cada llamada."""
    def falso(args, *a, **kw):
        nombre = os.path.basename(str(args[0])) if args else ""
        if nombre in respuestas:
            if plazos is not None:
                plazos.append((nombre, kw.get("timeout")))
            salida = respuestas[nombre]
            if callable(salida):
                salida = salida(args)
            if kw.get("text") or kw.get("universal_newlines") or kw.get("encoding"):
                out = salida.decode(kw.get("encoding") or "utf-8", kw.get("errors") or "strict")
            else:
                out = salida
            return subprocess.CompletedProcess(args, 0, stdout=out, stderr=b"")
        return _REAL_RUN(args, *a, **kw)
    return mock.patch.object(subprocess, "run", falso)


def _vencido(nombres: set):
    """Las órdenes de `nombres` vencen (TimeoutExpired); el resto sigue siendo real."""
    def falso(args, *a, **kw):
        nombre = os.path.basename(str(args[0])) if args else ""
        if nombre in nombres:
            raise subprocess.TimeoutExpired(args, kw.get("timeout"))
        return _REAL_RUN(args, *a, **kw)
    return falso


class TestProcesoFalsoLatin1(unittest.TestCase):
    """Punta a punta con procesos reales: un argv con bytes Latin-1 no rompe las búsquedas ni las deja sin hallazgos."""

    def setUp(self):
        self.ms = _cargar_script("mcode-servidor", "mcode_servidor_pgreps")
        self.hijos: list[subprocess.Popen] = []

    def tearDown(self):
        for p in self.hijos:
            try:
                p.kill()   # solo los PID que lancé: nada de pkill por patrón
            except OSError:
                pass
            try:
                p.wait(timeout=5)
            except Exception:
                pass

    def _lanzar(self, orden: list) -> subprocess.Popen:
        p = subprocess.Popen(orden, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.hijos.append(p)
        return p

    def _hasta_que(self, buscar, esperado: str, limite: float = 10.0) -> list:
        """Espera a que el proceso aparezca en la búsqueda (la tabla tarda en verse bajo carga); devuelve la última."""
        fin = time.monotonic() + limite
        resultado = buscar()
        while esperado not in resultado and time.monotonic() < fin:
            time.sleep(0.2)
            resultado = buscar()
        return resultado

    def test_pids_mtplx_y_otros_llama_servers_encuentran_el_falso_con_byte_latin1(self):
        falso = self._lanzar([sys.executable, "-c", "import time; time.sleep(120)",
                              "mtplx", "serve", "--modelo", b"/modelos/\xe1qwen.gguf"])
        pids = self._hasta_que(self.ms.pids_mtplx, str(falso.pid))
        self.assertIn(str(falso.pid), pids)
        ajenos = self.ms.otros_llama_servers()
        hallados = [(pid, cmd) for pid, cmd in ajenos if pid == falso.pid]
        self.assertTrue(hallados, f"el mtplx falso con byte Latin-1 no está en {ajenos}")
        cmd = hallados[0][1]
        self.assertIn("mtplx", cmd)
        cmd.encode("utf-8")   # apto para mostrar: sin surrogates sueltos

    def test_un_ajeno_con_byte_latin1_no_casa_y_no_tapa_al_que_si(self):
        ajeno = self._lanzar([sys.executable, "-c", "import time; time.sleep(120)",
                              "otro-servicio", "--datos", b"/d/\xe1"])
        cierto = self._lanzar([sys.executable, "-c", "import time; time.sleep(120)",
                               "mtplx", "serve", "--modelo", b"/m/\xe1.gguf"])
        pids = self._hasta_que(self.ms.pids_mtplx, str(cierto.pid))
        self.assertNotIn(str(ajeno.pid), pids)
        self.assertIn(str(cierto.pid), pids)


class TestBusquedasConBytesNoUtf8(unittest.TestCase):
    """Cada búsqueda lee la tabla por el lector único: los bytes no UTF-8 no la rompen, la comparación de rutas
    conserva el byte y lo que se devuelve para mostrar no trae surrogates sueltos."""

    def setUp(self):
        self.ms = _cargar_script("mcode-servidor", "mcode_servidor_pgreps")

    def test_pids_de_devuelve_los_pids_tambien_si_pgrep_no_contesta(self):
        with _falso_run({"pgrep": b"4242\n4243\n"}):
            self.assertEqual(self.ms.pids_de("llama-server"), ["4242", "4243"])
        # Si `pgrep` no contesta, lo dice el núcleo: una lista vacía se leería como «no hay ninguno».
        from gestor_modelos import procesos
        rutas = {4242: "/opt/rt/llama-server", 4244: "/bin/zsh"}
        with mock.patch.object(subprocess, "run", _vencido({"pgrep"})), \
                entorno.sustituir_en_modulos(self.ms, "procesos_bsd", lambda: rutas), \
                mock.patch.object(procesos, "ruta_ejecutable", rutas.get):
            self.assertEqual(self.ms.pids_de("llama-server"), ["4242"])

    def test_pids_sushi_exige_ejecutable_sushi_y_conserva_la_ruta(self):
        def ps(args):
            if "-axo" in args:   # lectura completa de la tabla (pids_de_patrones)
                return b"4242 /opt/rt-\xe1/sushi serve --dir /datos/\xe1\n"
            if "comm=" in args:
                return b"/opt/rt-\xe1/sushi\n"
            return b"/opt/rt-\xe1/sushi serve --dir /datos/\xe1\n"
        with _falso_run({"ps": ps}):
            self.assertEqual(self.ms.pids_sushi(), ["4242"])

        def ps_shell(args):
            if "-axo" in args:
                return b"4242 /bin/zsh -c 'sushi serve'\n"
            return b"/bin/zsh\n"
        with _falso_run({"ps": ps_shell}):
            self.assertEqual(self.ms.pids_sushi(), [])   # una shell que menciona el texto no es Sushi

    def test_pids_mtplx_exige_python_y_no_cae_con_el_byte(self):
        def ps(args):
            if "-axo" in args:   # dos casan con el patrón: uno es Python y otro una shell que menciona el texto
                return (b"4242 /opt/rt-\xe1/Python mtplx serve --modelo /m/\xe1.gguf\n"
                        b"777 /bin/zsh mtplx serve\n")
            return b"/opt/rt-\xe1/Python\n" if args[args.index("-p") + 1] == "4242" else b"/bin/zsh\n"
        with _falso_run({"ps": ps}):
            self.assertEqual(self.ms.pids_mtplx(), ["4242"])

    def test_otros_llama_servers_muestra_sin_surrogates_y_excluye_lo_que_no_carga(self):
        def pgrep_x(args):
            return b"4242\n4243\n4244\n" if "-x" in args and args[2] == "llama-server" else b""

        def ps(args):
            if "-axo" in args:   # sin mtplx ni sushi en la tabla
                return b""
            pid = args[args.index("-p") + 1]
            if pid == "4242":
                return b"/opt/rt-\xe1/llama-server --port 8790 --model /modelos/\xe1/m.gguf\n"
            if pid == "4243":
                return b"/opt/rt-\xe1/llama-server --port 8791 --model x\n"   # nuestro puerto: no es ajeno
            return b"/opt/rt-\xe1/llama-server --version\n"                   # informativa: no carga modelo

        with _falso_run({"pgrep": pgrep_x, "ps": ps}):
            ajenos = self.ms.otros_llama_servers()
        self.assertEqual([pid for pid, _ in ajenos], [4242])
        cmd = ajenos[0][1]
        self.assertIn("llama-server", cmd)
        self.assertIn("\ufffd", cmd)       # el byte Latin-1 queda sustituido para mostrar
        cmd.encode("utf-8")               # sin surrogates sueltos: se puede imprimir

    def test_recoger_backend_huerfano_solo_toca_al_servidor_que_escucha(self):
        def ps_comm(args):
            pid = args[args.index("-p") + 1]
            if pid == "4242":
                return b"/opt/rt-\xe1/llama-server\n"   # servidor de modelos en nuestro puerto: huérfano
            return b"/opt/rt-\xe1/otro-bin\n"           # no es servidor: no se le toca

        kills: list = []
        with _falso_run({"lsof": b"4242\n4243\n", "ps": ps_comm}), \
             mock.patch.object(self.ms.os, "kill", lambda pid, sig: kills.append((pid, sig))), \
             entorno.sustituir_en_modulos(self.ms, "proceso_vivo", lambda pid: False):
            self.ms.recoger_backend_huerfano()
        self.assertEqual(kills, [(4242, signal.SIGTERM)])


class TestPlazoEnBusquedas(unittest.TestCase):
    def setUp(self):
        self.ms = _cargar_script("mcode-servidor", "mcode_servidor_pgreps")

    def test_toda_busqueda_de_procesos_lleva_plazo(self):
        """Toda lectura de la tabla (ps, pgrep y lsof) pasa por el lector con plazo: una orden colgada no bloquea
        al gestor para siempre. Se registra el timeout de cada llamada."""
        plazos: list = []
        with _falso_run({"pgrep": b"4242\n", "ps": b"4242 /opt/rt-\xe1/llama-server --port 8790\n",
                         "lsof": b"4242\n"}, plazos), \
             mock.patch.object(self.ms.os, "kill"), \
             entorno.sustituir_en_modulos(self.ms, "proceso_vivo", lambda pid: False):
            self.ms.pids_de("llama-server")
            self.ms.pids_mtplx()
            self.ms.pids_sushi()
            self.ms.otros_llama_servers()
            self.ms.recoger_backend_huerfano()
        self.assertTrue(plazos)
        self.assertTrue(all(t is not None and 0 < t <= tabla_procesos.PLAZO_S for _, t in plazos), plazos)


class TestLanzadorYControl(unittest.TestCase):
    """El resto de búsquedas del backend (lanzador de megakernel y modelos-control) pasan por el mismo lector:
    cierran lo que deben, se salta lo que no pueden confirmar y no revientan."""

    def test_retirar_huerfanos_cierra_mkserve_y_el_vigia_cuyo_ppid_es_1(self):
        lz = importlib.import_module("gestor_modelos.lanzador_megakernel")

        def ps(args):
            if "-axo" in args:   # huérfano de mkserve y su vigía `log stream` en la tabla
                return (f"4242 python -m mkserve serve --workdir {lz.NVME}/trabajo\n"
                        "4243 /usr/bin/log stream --style compact --predicate "
                        'eventMessage CONTAINS[c] "GPU Restart"\n').encode()
            return b"1\n"        # ppid 1: colgado de launchd, huérfano de un lanzador muerto

        kills: list = []
        with _falso_run({"ps": ps}), \
             mock.patch.object(lz.os, "kill", lambda pid, sig: kills.append((pid, sig))), \
             mock.patch.object(lz.time, "sleep"):
            lz.retirar_huerfanos()
        self.assertIn((4242, signal.SIGTERM), kills)
        self.assertIn((4242, signal.SIGKILL), kills)
        self.assertIn((4243, signal.SIGTERM), kills)

    def test_retirar_huerfanos_sin_dato_a_tiempo_no_cierra_ni_revienta(self):
        lz = importlib.import_module("gestor_modelos.lanzador_megakernel")
        with mock.patch.object(subprocess, "run", _vencido({"ps", "pgrep"})), \
             mock.patch.object(lz.os, "kill") as matar, mock.patch.object(lz.time, "sleep"):
            lz.retirar_huerfanos()   # sin dato a tiempo: no se cierra lo que no se puede confirmar
        matar.assert_not_called()

    def test_parar_servicio_cierra_el_arbol_entero_del_lanzador_atascado(self):
        mc = _cargar_script("modelos-control", "modelos_control_pgreps")

        def launchctl(args):
            return b'"PID" = 4242;\n' if "list" in args else b""

        cerrados: list = []
        tabla = {4242: (1, 4242, 0), 4243: (4242, 4242, 0), 4244: (4242, 4242, 0), 4245: (1, 4245, 0)}
        with _falso_run({"launchctl": launchctl, "ps": b"", "lsof": b""}), \
             mock.patch.object(mc._proc, "procesos_bsd", lambda: tabla), \
             mock.patch.object(mc, "cerrar", lambda pid: cerrados.append(pid)), \
             mock.patch.object(mc.time, "sleep"):
            mc.parar_servicio("ai.prueba.servicio-atascado", None)
        self.assertEqual(cerrados, [4243, 4244, 4242])


if __name__ == "__main__":
    unittest.main()