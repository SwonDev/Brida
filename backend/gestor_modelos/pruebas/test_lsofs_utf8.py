"""Las lecturas de lsof del backend toleran bytes que no son UTF-8.

`lsof` y `ps` devuelven bytes crudos: rutas de volúmenes externos y argv ajenos pueden traer
bytes que no son UTF-8, y el código anterior (`subprocess.run(..., text=True)`) abortaba con
`UnicodeDecodeError` y derribaba la pasada entera (la del vigilante, la de los servidores, la de
los entornos MLX). Esas lecturas pasan ahora por el lector único `tabla_procesos.salida_ps`
(una sola decodificación, con plazo, y `exacta=True` donde se comparan rutas).

Tres frentes: (1) procesos reales con argv Latin-1, un par TCP real y un archivo real bajo `mlx/`
encontrados punta a punta por los lectores convertidos, sin mocks de lectura; (2) salidas falsas de
`ps`/`lsof` con bytes no UTF-8 para cada consumidor, con casos negativos y degradación; (3) plazo
declarado en cada lectura convertida y una guarda AST de que ningún archivo de producto vuelve a
leer lsof con `subprocess` crudo (lista literal o nombre que la apunte).

Nota de plataforma: APFS rechaza nombres de archivo que no son UTF-8 (Errno 92), así que la ruta
Latin-1 real no se puede crear en los volúmenes internos; el vector de rutas no UTF-8 llega desde
volúmenes externos de usuario. El argv Latin-1 sí es real y se prueba punta a punta.
"""
from __future__ import annotations

import ast
import atexit
import importlib.util
import os
import selectors
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
if LIB not in sys.path:
    sys.path.insert(0, LIB)

from gestor_modelos import mlx_entornos, tabla_procesos  # noqa: E402

_RAIZ = Path(LIB).resolve()
_REAL_RUN = subprocess.run
_EXCEPCION_TIMEOUT = subprocess.TimeoutExpired

_SERVIDOR_PRUEBA = """
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0))
s.listen(8)
print("LISTO", s.getsockname()[1], flush=True)
conex = []
while True:
    try:
        con, _ = s.accept()
        conex.append(con)   # la conexión queda abierta: el par ESTABLISHED debe persistir para lsof
    except OSError:
        break
"""

_ABRE_ARCHIVO = """
import sys, time
f = open(sys.argv[1], "rb")
f.read()
time.sleep(60)
"""


def _entorno_limpio() -> dict[str, str]:
    env = dict(os.environ)
    for var in ("GH_TOKEN", "GITHUB_TOKEN", "GITHUB_PERSONAL_ACCESS_TOKEN"):
        env.pop(var, None)
    return env


def _cargar_script(nombre: str, modulo: str):
    """Carga un script de `backend/bin` como módulo; su `__main__` no corre al importar."""
    cargador = SourceFileLoader(modulo, str(_RAIZ / "bin" / nombre))
    mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(modulo, cargador))
    cargador.exec_module(mod)
    return mod


_VIGILANTE: tuple[object, str] | None = None


def _vigilante():
    """modelos-vigilante bajo prueba, con un HOME falso.

    El HOME temporal se conserva hasta el final del proceso (las pruebas de
    procesos reales escriben el servidor ahí) y se borra al salir.
    """
    global _VIGILANTE
    if _VIGILANTE is None:
        home_tmp = tempfile.mkdtemp(prefix="lsofs-utf8-home-")
        atexit.register(shutil.rmtree, home_tmp, ignore_errors=True)
        viejo_home = os.environ.get("HOME")
        viejo_path = list(sys.path)
        os.environ["HOME"] = home_tmp
        try:
            sys.path.insert(0, str(_RAIZ))
            mod = _cargar_script("modelos-vigilante", "modelos_vigilante_prueba")
        finally:
            if viejo_home is None:
                os.environ.pop("HOME", None)
            else:
                os.environ["HOME"] = viejo_home
            sys.path[:] = viejo_path
        _VIGILANTE = (mod, home_tmp)
    return _VIGILANTE[0]


def _mc():
    return _vigilante().mc


def _home_tmp() -> str:
    _vigilante()
    return _VIGILANTE[1]


def _falso_run(respuestas: dict, plazos: list | None = None):
    """Sustituye `subprocess.run`: los comandos listados devuelven bytes (o lanzan la excepción
    indicada) y el código los decodifica igual que en producción — modo texto con decodificación
    estricta, como el código anterior. Los no listados pasan al run real (`ps`, `footprint`)."""
    def run(comando, *args, **kwargs):
        basename = os.path.basename(str(comando[0]))
        if basename not in respuestas:
            return _REAL_RUN(comando, *args, **kwargs)
        entrada = respuestas[basename]
        if callable(entrada):
            entrada = entrada()
        if isinstance(entrada, BaseException):
            raise entrada
        if plazos is not None:
            plazos.append(kwargs.get("timeout"))
        texto = kwargs.get("text", False)
        datos = entrada.decode("utf-8", kwargs.get("errors") or "strict") if texto else entrada
        return subprocess.CompletedProcess(comando, 0, datos, "" if texto else b"")
    return run


class PruebasBase(unittest.TestCase):
    """Falso run por prueba, restaurado al salir de cada una."""

    def setUp(self):
        self.plazos: list = []
        subprocess.run = _falso_run({}, self.plazos)

    def tearDown(self):
        subprocess.run = _REAL_RUN

    def _patch(self, obj, nombre, valor):
        """Sustituye un atributo del módulo bajo prueba y lo restaura al salir de la prueba."""
        viejo = getattr(obj, nombre)
        setattr(obj, nombre, valor)
        self.addCleanup(setattr, obj, nombre, viejo)

    def _instalar(self, respuestas: dict) -> None:
        subprocess.run = _falso_run(respuestas, self.plazos)


class TestLsofConBytesNoUtf8(PruebasBase):
    """Salidas falsas con bytes no UTF-8: el código anterior abortaba al decodificar."""

    def test_servidores_puerto_desde_tabla_con_bytes_no_utf8(self):
        ps = b"4242 524288 mlx-serve --modelo /modelos/\xe1.gguf\n"
        tabla = (b"COMMAND   PID    USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME\n"
                 b"srv\xe1  4242  usuario   5u  IPv4  0x123      0t0  TCP 127.0.0.1:8790 (LISTEN)\n")
        self._instalar({"ps": ps, "lsof": tabla})
        filas = _mc().servidores()
        self.assertEqual(len(filas), 1)
        self.assertEqual(filas[0]["pid"], 4242)
        self.assertEqual(filas[0]["puertos"], [8790])
        self.assertGreaterEqual(filas[0]["ram_gib"], 0.5)
        self.assertTrue(filas[0]["orden"].startswith("mlx-serve"))

    def test_servidor_sin_puerto_devuelve_lista_vacia(self):
        ps = b"4242 524288 mlx-serve --modelo /modelos/modelo.gguf\n"
        cabecera = b"COMMAND   PID    USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME\n"
        self._instalar({"ps": ps, "lsof": cabecera})
        filas = _mc().servidores()
        self.assertEqual(len(filas), 1)
        self.assertEqual(filas[0]["puertos"], [])

    def test_servidores_lsof_colgado_propaga_timeout(self):
        ps = b"4242 524288 mlx-serve --modelo /modelos/modelo.gguf\n"
        self._instalar({"ps": ps, "lsof": _EXCEPCION_TIMEOUT("lsof", tabla_procesos.PLAZO_S)})
        with self.assertRaises(_EXCEPCION_TIMEOUT):
            _mc().servidores()

    def test_procesos_con_mlx_pid_con_ruta_no_utf8(self):
        self._instalar({"lsof": b"p4242\nn/modelos/mlx/modelo\xe1.gguf\n"})
        self.assertEqual(mlx_entornos.procesos_con_mlx("/modelos"), [4242])

    def test_procesos_con_mlx_sin_archivos_mlx_devuelve_vacio(self):
        self._instalar({"lsof": b"p4243\nn/otro/carpeta/archivo.bin\n"})
        self.assertEqual(mlx_entornos.procesos_con_mlx("/modelos"), [])

    def test_procesos_con_mlx_lsof_colgado_propaga(self):
        self._instalar({"lsof": _EXCEPCION_TIMEOUT("lsof", 180)})
        with self.assertRaises(_EXCEPCION_TIMEOUT):
            mlx_entornos.procesos_con_mlx("/modelos")


class TestProcesosRealesLatin1(PruebasBase):
    """Punta a punta con procesos reales: argv Latin-1 en `ps`, par TCP, archivo bajo `mlx/`."""

    def setUp(self):
        super().setUp()
        self.lanzados: list[subprocess.Popen] = []
        self.directorios: list[str] = []

    def tearDown(self):
        for proc in self.lanzados:
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=10)
        for ruta in self.directorios:
            shutil.rmtree(ruta, ignore_errors=True)
        super().tearDown()

    def _servidor(self, argv_extra: list) -> tuple[subprocess.Popen, int]:
        home_tmp = _home_tmp()   # el singleton lo conserva; atexit lo borra al salir
        script = os.path.join(home_tmp, "servidor_prueba.py")
        with open(script, "w", encoding="utf-8") as f:
            f.write(_SERVIDOR_PRUEBA)
        proc = subprocess.Popen([sys.executable, script, *argv_extra],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=_entorno_limpio())
        self.lanzados.append(proc)
        sel = selectors.DefaultSelector()
        try:
            sel.register(proc.stdout, selectors.EVENT_READ)
            if not sel.select(timeout=20):
                self.fail("el servidor de prueba no arrancó")
            linea = proc.stdout.readline()
        finally:
            sel.close()
        if not linea.startswith(b"LISTO "):
            # stderr solo si el servidor ya terminó: `read()` sobre un pipe vivo se bloquea.
            detalle = proc.stderr.read() if proc.poll() is not None else b"(servidor vivo)"
            self.fail(f"servidor sin LISTO: {linea!r} {detalle!r}")
        return proc, int(linea.split()[1])

    def test_servidor_con_argv_latin1_aparece_en_servidores(self):
        proc, puerto = self._servidor(["mlx-serve", "--modelo", b"/modelos/\xe1.gguf"])
        filas = _mc().servidores()
        fila = next((f for f in filas if f["pid"] == proc.pid), None)
        self.assertIsNotNone(fila, "el servidor con argv Latin-1 no aparece en servidores()")
        # `puertos` prueba el camino completo: el PATRON casó contra la orden real (con bytes
        # Latin-1 en argv, decodificados sin abortar) y la tabla lsof aportó el puerto.
        self.assertIn(puerto, fila["puertos"])

    def test_conexiones_cuenta_par_tcp_real(self):
        proc, puerto = self._servidor(["mlx-serve", "--modelo", "/modelos/modelo.gguf"])
        cliente = socket.create_connection(("127.0.0.1", puerto), timeout=5)
        try:
            conexiones = 0
            for _ in range(30):
                conexiones = _vigilante().conexiones(puerto)
                if conexiones >= 1:
                    break
                time.sleep(0.1)
            self.assertGreaterEqual(conexiones, 1)
        finally:
            cliente.close()

    def test_proceso_con_archivo_bajo_mlx_aparece_en_procesos_con_mlx(self):
        sp = tempfile.mkdtemp(prefix="lsofs-utf8-mlx-")
        self.directorios.append(sp)
        os.makedirs(os.path.join(sp, "mlx"), exist_ok=True)
        archivo = os.path.join(sp, "mlx", "modelo.gguf")
        with open(archivo, "wb") as f:
            f.write(b"pieza de prueba")
        holder = os.path.join(sp, "abre.py")
        with open(holder, "w", encoding="utf-8") as f:
            f.write(_ABRE_ARCHIVO)
        proc = subprocess.Popen([sys.executable, holder, archivo],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=_entorno_limpio())
        self.lanzados.append(proc)
        pids: list[int] = []
        for _ in range(50):
            pids = mlx_entornos.procesos_con_mlx(sp)
            if proc.pid in pids:
                break
            time.sleep(0.1)
        self.assertIn(proc.pid, pids)

    def test_procesos_con_mlx_sin_archivos_no_incluye_pid(self):
        sp = tempfile.mkdtemp(prefix="lsofs-utf8-mlx-vacio-")
        self.directorios.append(sp)
        os.makedirs(os.path.join(sp, "mlx"), exist_ok=True)
        self.assertEqual(mlx_entornos.procesos_con_mlx(sp), [])


class TestPlazoEnLsof(PruebasBase):
    """Cada lectura convertida declara plazo: el código anterior dejaba `timeout=None` en cinco."""

    def test_servidores_declara_plazo(self):
        self._instalar({"ps": b""})
        self.assertEqual(_mc().servidores(), [])
        self.assertEqual(self.plazos, [tabla_procesos.PLAZO_S])

    def test_procesos_con_mlx_declara_plazo(self):
        self._instalar({"lsof": b""})
        self.assertEqual(mlx_entornos.procesos_con_mlx("/modelos"), [])
        self.assertEqual(self.plazos, [180])

    def test_retirar_huerfano_ollama_declara_plazo(self):
        from gestor_modelos import adaptador_ollama
        self._instalar({"lsof": b""})
        adaptador_ollama._retirar_huerfano(8790, "/bin/echo")
        self.assertEqual(self.plazos, [tabla_procesos.PLAZO_S])

    def test_retirar_huerfano_omlx_declara_plazo(self):
        from gestor_modelos import adaptador_omlx
        self._instalar({"lsof": b""})
        adaptador_omlx._retirar_huerfano(8790, "/bin/echo")
        self.assertEqual(self.plazos, [tabla_procesos.PLAZO_S])

    def test_retirar_huerfano_magnitude_declara_plazo(self):
        from gestor_modelos import adaptador_magnitude
        self._instalar({"lsof": b""})
        adaptador_magnitude._retirar_huerfano()
        self.assertEqual(self.plazos, [tabla_procesos.PLAZO_S])


class TestReinicioSoloConCeroConocido(PruebasBase):
    """Un lsof sin respuesta no puede contar como cero conexiones: de ese cero depende un
    reinicio (`vigilar_servicios`). Un dato desconocido (None) no reinicia ni cierra nada."""

    def _pasada(self, conexiones: int | None) -> list:
        """Recorre `vigilar_servicios` con RAM alta, registro quieto y servicio que responde a
        /health; devuelve las llamadas a `reiniciar` como (ident, motivo)."""
        mv = _vigilante()
        self._patch(mv.mc._proc, "conexiones", lambda _puerto: conexiones)
        reinicios: list = []
        self._patch(mv, "reiniciar", lambda ident, spec, motivo, est, pid=None: reinicios.append((ident, motivo)))
        self._patch(mv, "launchd", lambda servicio: (4242, None))
        self._patch(mv, "quieto_s", lambda servicio: 400.0)
        self._patch(mv, "limite_memoria", lambda spec: 1.0)
        self._patch(mv.mc, "servidores", lambda: [{"pid": 4242, "ram_gib": 5.0, "puertos": [8790]}])
        self._patch(mv.mc, "get", lambda url, plazo=5: {"ok": True})
        mv.vigilar_servicios({}, {"svc": {"propio": True, "servicio": "svc.prueba", "puerto": 8790}})
        return reinicios

    def test_sin_saber_las_conexiones_no_reinicia(self):
        self.assertEqual(self._pasada(None), [], "no saberlo no puede reiniciar un servicio")

    def test_cero_conocido_si_reinicia(self):
        reinicios = self._pasada(0)
        self.assertEqual([ident for ident, _motivo in reinicios], ["svc"])

    def test_conexiones_vivas_no_reinicia(self):
        self.assertEqual(self._pasada(2), [])

    def test_si_launchd_no_contesta_no_cierra_a_quien_ocupa_el_puerto(self):
        """Sin PID, el vigilante da el servicio por apagado y cierra a quien tenga su puerto: puede ser el modelo."""
        vencido = subprocess.TimeoutExpired("launchctl", 15)
        for fallo in (subprocess.CompletedProcess(["launchctl"], 5, "", "Input/output error"), vencido):
            def run(*_a, fallo=fallo, **_k):
                if isinstance(fallo, Exception):
                    raise fallo
                return fallo
            mv, cerrados = _vigilante(), []
            self._patch(mv.subprocess, "run", run)
            self._patch(mv.mc, "servidores", lambda: [{"pid": 4242, "ram_gib": 5.0, "puertos": [8790]}])
            self._patch(mv.mc, "cerrar", cerrados.append)
            mv.vigilar_servicios({}, {"svc": {"propio": True, "servicio": "svc.prueba", "puerto": 8790}})
            self.assertEqual(cerrados, [])


class TestPasadaDeServiciosAcotada(PruebasBase):
    """Una lectura que no responde dentro de la pasada de servicios se registra y el resto de la
    pasada sigue; el estado se guarda al final de `vigilar` y la siguiente arranca limpia."""

    def test_lo_que_no_responde_no_derriba_la_pasada(self):
        mv = _vigilante()

        def colgado(est, cat):
            raise _EXCEPCION_TIMEOUT("lsof", tabla_procesos.PLAZO_S)

        registros: list = []
        self._patch(mv, "vigilar_servicios", colgado)
        self._patch(mv, "log", lambda mensaje: registros.append(mensaje))
        mv.pasada_servicios({}, {})   # no lanza: el resto de la pasada sigue
        mv.pasada_servicios({}, {})   # la pasada siguiente arranca igual de limpia
        self.assertEqual(len(registros), 2)
        self.assertIn("TimeoutExpired", registros[0])


def _lsof_crudo_en(codigo: str) -> list[int]:
    """Líneas con una lectura cruda de lsof: `subprocess.run/Popen/check_output` cuyo primer
    argumento es una lista literal con «lsof» (a secas o `/usr/sbin/lsof`) o un nombre asignado
    en el mismo módulo a esa lista (la indirección `cmd = ["lsof", …]` también cuenta)."""
    arbol = ast.parse(codigo)
    nombres: set[str] = set()
    for nodo in ast.walk(arbol):
        destino = None
        if isinstance(nodo, ast.Assign) and isinstance(nodo.value, (ast.List, ast.Tuple)) and nodo.targets:
            destino = nodo.targets[0]
        elif isinstance(nodo, ast.AnnAssign) and isinstance(nodo.value, (ast.List, ast.Tuple)):
            destino = nodo.target
        if isinstance(destino, ast.Name) and any(
                isinstance(el, ast.Constant) and isinstance(el.value, str)
                and (el.value == "lsof" or el.value.endswith("/lsof"))
                for el in nodo.value.elts):
            nombres.add(destino.id)
    lineas: list[int] = []
    for nodo in ast.walk(arbol):
        if not (isinstance(nodo, ast.Call) and isinstance(nodo.func, ast.Attribute)
                and isinstance(nodo.func.value, ast.Name) and nodo.func.value.id == "subprocess"
                and nodo.func.attr in ("run", "Popen", "check_output") and nodo.args):
            continue
        arg = nodo.args[0]
        if isinstance(arg, (ast.List, ast.Tuple)):
            crudo = any(isinstance(el, ast.Constant) and isinstance(el.value, str)
                        and (el.value == "lsof" or el.value.endswith("/lsof")) for el in arg.elts)
        else:
            crudo = isinstance(arg, ast.Name) and arg.id in nombres
        if crudo:
            lineas.append(nodo.lineno)
    return lineas


class TestGuardaLsofCrudo(unittest.TestCase):
    """Guarda de regresión: ningún archivo de producto vuelve a leer lsof con `subprocess` crudo
    (lista literal o nombre que la apunte). Excepciones documentadas: `pruebas/` (pruebas) y
    `guarda_pruebas.py` (infraestructura de la guarda con ejecutor inyectable). Los scripts de
    shell de `bin` no son Python: fuera de alcance."""

    def test_ningun_archivo_de_producto_le_lsof_con_subprocess_run(self):
        paquete = _RAIZ / "gestor_modelos"
        candidatos = [*sorted((_RAIZ / "bin").iterdir()), *sorted(paquete.glob("*.py")), *sorted(paquete.glob("servidor/*.py"))]
        violaciones: list[str] = []
        for ruta in candidatos:
            if not ruta.is_file() or ruta.name == "guarda_pruebas.py":
                continue
            try:
                lineas = _lsof_crudo_en(ruta.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError, SyntaxError):
                continue
            violaciones += [f"{ruta.name}:{n}" for n in lineas]
        self.assertEqual(violaciones, [], f"lecturas crudas de lsof: {violaciones}")

    def test_la_guarda_detecta_la_indireccion_cmd(self):
        """Una copia mutada con `cmd = ["lsof", …]` y `subprocess.run(cmd)` debe fallar."""
        mutado = ('import subprocess\n'
                  'cmd = ["lsof", "-t", "/x"]\n'
                  'subprocess.run(cmd, capture_output=True)\n')
        self.assertEqual(_lsof_crudo_en(mutado), [3])
        popen = 'import subprocess\nsubprocess.Popen(["/usr/sbin/lsof", "-nP", "-t", "/x"])\n'
        self.assertEqual(_lsof_crudo_en(popen), [2])
        limpio = 'import subprocess\nsubprocess.run(["ps", "-axo", "pid="], capture_output=True)\n'
        self.assertEqual(_lsof_crudo_en(limpio), [])


if __name__ == "__main__":
    unittest.main()