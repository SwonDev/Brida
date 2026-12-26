"""Privacidad de los registros de los motores: el redactor, la limpieza en el sitio, el sitecustomize de MTPLX con su
propio Python y el filtro de mlx-serve en los dos caminos de arranque de mcode-servidor. Todo con ficheros
temporales y procesos falsos: no carga ningún modelo ni toca los registros reales."""
from __future__ import annotations

import ast
import contextlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos import privacidad as pv   # noqa: E402
from gestor_modelos.pruebas import entorno   # noqa: E402
from gestor_modelos.pruebas import fixture_mtplx  # noqa: E402

H = os.path.expanduser("~")
MTPLX = f"{H}/.local/share/uv/tools/mtplx"
SITE = f"{MTPLX}/lib/python3.12/site-packages/mtplx"
BACKEND = Path(__file__).resolve().parents[2]
PRIVACIDAD_MTPLX = Path(__file__).resolve().parents[1] / "privacidad_mtplx"
SERVIDOR = entorno.binario_repositorio("mcode-servidor")
FILTRO = str(Path(LIB) / "gestor_modelos" / "privacidad.py")

_RUNTIME_FIXTURE_TEMPORAL: tempfile.TemporaryDirectory | None = None


def setUpModule() -> None:
    """Copia el fixture MTPLX a esta prueba aislada sin descubrir el runtime instalado."""
    global _RUNTIME_FIXTURE_TEMPORAL
    if os.environ.get("MTPLX_RUNTIME_READONLY_ROOT"):
        return
    sandbox = os.environ.get("GESTOR_PRUEBA")
    if not sandbox:
        os.environ["MTPLX_RUNTIME_READONLY_SKIP_REASON"] = "GESTOR_PRUEBA no está definido"
        return

    fuente = Path(__file__).parent / "fixtures" / "mtplx-runtime"
    _RUNTIME_FIXTURE_TEMPORAL = tempfile.TemporaryDirectory(
        prefix="mtplx-runtime-fixture-", dir=sandbox
    )
    destino = Path(_RUNTIME_FIXTURE_TEMPORAL.name) / "runtime"
    try:
        fixture_mtplx.copiar_arbol_sin_enlaces(fuente, destino, sandbox)
    except BaseException:
        _RUNTIME_FIXTURE_TEMPORAL.cleanup()
        _RUNTIME_FIXTURE_TEMPORAL = None
        raise
    os.environ["MTPLX_RUNTIME_READONLY_ROOT"] = str(destino)
    os.environ.pop("MTPLX_RUNTIME_READONLY_SKIP_REASON", None)


def tearDownModule() -> None:
    """Retira la variable de proceso y la copia que solo pertenecen a esta prueba."""
    global _RUNTIME_FIXTURE_TEMPORAL
    if _RUNTIME_FIXTURE_TEMPORAL is None:
        return
    destino = str(Path(_RUNTIME_FIXTURE_TEMPORAL.name) / "runtime")
    if os.environ.get("MTPLX_RUNTIME_READONLY_ROOT") == destino:
        os.environ.pop("MTPLX_RUNTIME_READONLY_ROOT", None)
    _RUNTIME_FIXTURE_TEMPORAL.cleanup()
    _RUNTIME_FIXTURE_TEMPORAL = None


def _fotografiar_mtimes_runtime_mtplx(origen: str | os.PathLike) -> dict[str, int] | None:
    """Registra mtimes del fixture confinado para demostrar que las guardas no lo modifican."""
    raiz, motivo = fixture_mtplx.resolver_en_gestor_prueba(origen, os.environ.get("GESTOR_PRUEBA"))
    if not raiz:
        if motivo:
            print(f"Guardas de deriva MTPLX omitidas: {motivo}")
        return None
    version = Path(raiz) / "mtplx" / "3.0.0"
    if not version.is_dir():
        return None

    mtimes = {".": version.stat().st_mtime_ns}
    for carpeta, directorios, archivos in os.walk(version, topdown=True, followlinks=False):
        raiz = Path(carpeta)
        for nombre in sorted((*directorios, *archivos)):
            ruta = raiz / nombre
            mtimes[ruta.relative_to(version).as_posix()] = ruta.lstat().st_mtime_ns
    return mtimes


def _afirmar_mtimes_runtime_mtplx_sin_cambios(
    origen: str | os.PathLike, antes: dict[str, int] | None
) -> None:
    despues = _fotografiar_mtimes_runtime_mtplx(origen)
    if antes != despues:
        rutas = sorted(ruta for ruta in set(antes or {}) | set(despues or {})
                       if (antes or {}).get(ruta) != (despues or {}).get(ruta))
        detalle = ", ".join(rutas[:10]) or "raíz del runtime"
        raise AssertionError(f"Cambió un mtime del runtime MTPLX de solo lectura: {detalle}")


@contextlib.contextmanager
def _runtimes_mtplx_para_prueba():
    """Expone solo el fixture MTPLX ya confinado al sandbox de esta prueba."""
    origen = os.environ.get("MTPLX_RUNTIME_READONLY_ROOT")
    if not origen:
        yield None
        return
    raiz, motivo = fixture_mtplx.resolver_en_gestor_prueba(origen, os.environ.get("GESTOR_PRUEBA"))
    if not raiz:
        print(f"Guardas de deriva MTPLX omitidas: {motivo}")
        yield None
        return
    mtimes_antes = _fotografiar_mtimes_runtime_mtplx(raiz)
    try:
        yield Path(raiz)
    finally:
        _afirmar_mtimes_runtime_mtplx_sin_cambios(raiz, mtimes_antes)


def _expresion_numerica(nodo: ast.AST, variables: dict[str, int | bool]) -> int | bool:
    """Evalúa solo aritmética literal permitida de las dos funciones puras de memoria de MTPLX."""
    if isinstance(nodo, ast.Constant):
        return nodo.value
    if isinstance(nodo, ast.Name) and nodo.id in variables:
        return variables[nodo.id]
    if isinstance(nodo, ast.UnaryOp) and isinstance(nodo.op, ast.Not):
        return not _expresion_numerica(nodo.operand, variables)
    if isinstance(nodo, ast.BoolOp):
        valores = [_expresion_numerica(valor, variables) for valor in nodo.values]
        return all(valores) if isinstance(nodo.op, ast.And) else any(valores)
    if isinstance(nodo, ast.BinOp):
        izquierda = _expresion_numerica(nodo.left, variables)
        derecha = _expresion_numerica(nodo.right, variables)
        operaciones = {
            ast.Mult: lambda: izquierda * derecha,
            ast.FloorDiv: lambda: izquierda // derecha,
            ast.Pow: lambda: izquierda ** derecha,
        }
        operacion = operaciones.get(type(nodo.op))
        if operacion is not None:
            return operacion()
    if isinstance(nodo, ast.Compare) and len(nodo.ops) == len(nodo.comparators) == 1:
        izquierda = _expresion_numerica(nodo.left, variables)
        derecha = _expresion_numerica(nodo.comparators[0], variables)
        if isinstance(nodo.ops[0], ast.GtE):
            return izquierda >= derecha
    if isinstance(nodo, ast.Call) and isinstance(nodo.func, ast.Name):
        argumentos = [_expresion_numerica(arg, variables) for arg in nodo.args]
        funciones = {"int": int, "max": max, "min": min}
        funcion = funciones.get(nodo.func.id)
        if funcion is not None:
            return funcion(*argumentos)
    raise AssertionError(f"Expresión de memoria MTPLX no admitida en la guarda: {ast.dump(nodo)}")


def _funcion_mtplx(ruta: Path, nombre: str) -> ast.FunctionDef:
    arbol = ast.parse(ruta.read_text(encoding="utf-8"), filename=str(ruta))
    funcion = next((nodo for nodo in arbol.body if isinstance(nodo, ast.FunctionDef) and nodo.name == nombre), None)
    if funcion is None:
        raise AssertionError(f"MTPLX ya no declara {nombre} en {ruta.name}")
    return funcion


def _resultado_funcion_mtplx(funcion: ast.FunctionDef, bytes_ram: int) -> int:
    variables: dict[str, int | bool] = {"GIB": 1024**3, "total_ram_bytes": bytes_ram}
    for sentencia in funcion.body:
        if isinstance(sentencia, ast.Expr) and isinstance(sentencia.value, ast.Constant):
            continue
        if isinstance(sentencia, ast.If):
            if _expresion_numerica(sentencia.test, variables):
                retorno = next((nodo for nodo in sentencia.body if isinstance(nodo, ast.Return)), None)
                if retorno is not None:
                    return int(_expresion_numerica(retorno.value, variables))
            continue
        if isinstance(sentencia, ast.Return):
            return int(_expresion_numerica(sentencia.value, variables))
    raise AssertionError(f"La función instalada {funcion.name} no devolvió un resultado numérico")


def _funciones_servidor() -> dict:
    """entorno_backend, popen_backend y exec_backend con sus constantes, extraídas con ast (sin arrancar nada)."""
    ns = {"os": os, "sys": sys, "subprocess": subprocess, "rutas": rutas, "H": H, "LIB": LIB}
    for nombre in ("PRIVACIDAD_MTPLX", "FILTRO_PRIVACIDAD", "MOTORES_CON_FILTRO", "entorno_backend",
                   "popen_backend", "exec_backend"):
        nodo = entorno.nodo_servidor(nombre)
        exec(compile(ast.Module([nodo], []), "mcode-servidor", "exec"), ns)
    ns["FILTRO_PRIVACIDAD"] = [sys.executable, "-I", FILTRO, "--filtro"]
    return ns


class TestRedactor(unittest.TestCase):
    def test_servidor_y_filtro_salen_del_checkout(self):
        self.assertEqual(Path(SERVIDOR), Path(LIB) / "bin" / "mcode-servidor")
        self.assertEqual(Path(FILTRO), Path(LIB) / "gestor_modelos" / "privacidad.py")
    def test_vista_previa_de_mtplx_con_escapes(self):
        linea = json.dumps({"event": "mtplx_openai_generation", "tok_s": 93.1,
                            "text_preview": 'dijo "hola" \\ y\nadiós'}, ensure_ascii=False).encode() + b"\n"
        nueva = pv.Redactor().linea(linea)
        d = json.loads(nueva)
        self.assertEqual(d["text_preview"], "[redactado]")
        self.assertEqual(d["tok_s"], 93.1)
        self.assertEqual(pv.Redactor().linea(nueva), nueva)   # idempotente

    def test_linea_cortada_a_mitad_de_la_cadena(self):
        nueva = pv.Redactor().linea(b'{"event": "x", "text_preview": "empieza y se cort')
        self.assertEqual(nueva, b'{"event": "x", "text_preview": "[redactado]"')

    def test_prompt_de_mlx_serve_de_una_y_de_dos_lineas(self):
        datos = (b"  POST /v1/chat/completions (3 msgs, max_tokens=300, temp=0.6)\n"
                 b'  > "secreto de una l\xc3\xadnea"\n'
                 b"  prompt=46 tokens, max_gen=300, ctx=65536\n"
                 b'  > "<sistema> primera parte\n'
                 b'segunda parte del prompt..."\n'
                 b"[hot-cache] needed=3300 MB reclaimable=0 MB\n")
        nuevo, cambios = pv.redactar(datos)
        self.assertNotIn(b"secreto", nuevo)
        self.assertNotIn(b"parte", nuevo)
        self.assertEqual(cambios, 3)
        self.assertEqual(nuevo.count(b'  > "[redactado]"\n'), 2)
        self.assertIn(b"prompt=46 tokens", nuevo)
        self.assertIn(b"[hot-cache] needed=3300 MB", nuevo)
        self.assertEqual(pv.redactar(nuevo), (nuevo, 0))

    def test_bloque_sin_cierre_lo_corta_la_siguiente_linea_de_mlx_serve(self):
        nuevo, _ = pv.redactar(b'  > "abre\ncontinua sin cerrar\n  prompt=13 tokens, max_gen=1, ctx=65536\nsigue\n')
        self.assertEqual(nuevo, b'  > "[redactado]"\n  prompt=13 tokens, max_gen=1, ctx=65536\nsigue\n')

    def test_lo_demas_no_se_toca(self):
        for l in (b"2026-11-24 10:00:00,1 - omlx.server - INFO - Chat completion: 120 tokens\n",
                  b'{"event": "mtplx_ssd_session_cache_reconcile", "dir": f"{rutas.NVME}/mtplx"}\n',
                  b"[hot-cache] skipped oversized entry (14 tokens, 163.81 MB > 64 MB)\n"):
            self.assertEqual(pv.Redactor().linea(l), l)


class TestLimpiezaEnElSitio(unittest.TestCase):
    def test_mismo_inodo_y_sin_copias(self):
        with tempfile.TemporaryDirectory(prefix="privacidad-", dir=rutas.NVME_PRUEBAS) as d:
            ruta = f"{d}/servicio.log"
            with open(ruta, "wb") as f:
                f.write(b'arranque\n{"event": "g", "text_preview": "texto privado"}\n  > "prompt privado"\nfin\n')
            inodo = os.stat(ruta).st_ino
            self.assertEqual(pv.reescribir(ruta, aplicar=False), 2)
            self.assertEqual(pv.reescribir(ruta), 2)
            self.assertEqual(os.stat(ruta).st_ino, inodo)
            datos = open(ruta, "rb").read()
            self.assertNotIn(b"privado", datos)
            self.assertTrue(datos.startswith(b"arranque\n") and datos.endswith(b"fin\n"))
            self.assertEqual(os.listdir(d), ["servicio.log"])
            self.assertEqual(pv.reescribir(ruta, aplicar=False), 0)

    def test_generacion_completa_queda_en_redactado(self):
        with tempfile.TemporaryDirectory(prefix="privacidad-", dir=rutas.NVME_PRUEBAS) as d:
            ruta = f"{d}/chatcmpl-x.txt"
            open(ruta, "w").write("respuesta completa")
            self.assertEqual(pv.vaciar_generacion(ruta), 1)
            self.assertEqual(open(ruta).read(), "[redactado]\n")
            self.assertEqual(pv.vaciar_generacion(ruta, aplicar=False), 0)


class TestMtplx(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("test_privacidad requiere el aislamiento de la suite")

    def test_el_codigo_instalado_sigue_como_lo_supone_el_redactor(self):
        """Si una actualización de MTPLX cambia su contrato, hay que revisar privacidad_mtplx."""
        if not os.path.exists(f"{MTPLX}/bin/python"):
            self.skipTest("MTPLX no está instalado")
        openai = open(f"{SITE}/server/openai.py", encoding="utf-8").read()
        self.assertIn('"text_preview":', openai)
        inicio = openai.index("def _safe_stdout_print")
        self.assertIn("builtins.print(", openai[inicio:inicio + 1500])
        self.assertIn("MTPLX_FLIGHT_TEXT", open(f"{SITE}/server/flight_recorder.py", encoding="utf-8").read())

    def test_la_guardia_detecta_mtimes_cambiados_en_una_copia(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-mtime-", dir=os.environ["GESTOR_PRUEBA"]) as temporal:
            version = Path(temporal) / "mtplx" / "3.0.0"
            fuente = version / "server" / "openai.py"
            fuente.parent.mkdir(parents=True)
            fuente.write_text("# copia de prueba\n", encoding="utf-8")
            mtimes_antes = _fotografiar_mtimes_runtime_mtplx(temporal)
            info = fuente.stat()
            os.utime(fuente, ns=(info.st_atime_ns, info.st_mtime_ns + 2_000_000_000))

            with self.assertRaisesRegex(AssertionError, "Cambió un mtime"):
                _afirmar_mtimes_runtime_mtplx_sin_cambios(temporal, mtimes_antes)

    def test_el_fixture_mtplx_sigue_como_lo_supone_el_redactor(self):
        """Una deriva del contrato de privacidad del fixture MTPLX requiere revisión expresa."""
        with _runtimes_mtplx_para_prueba() as raiz:
            if raiz is None:
                self.skipTest(os.environ.get("MTPLX_RUNTIME_READONLY_SKIP_REASON", "no hay fixture MTPLX confinado"))
            sitios = sorted(raiz.glob("mtplx/3.0.0/venv/lib/python*/site-packages/mtplx"))
            if not sitios:
                self.fail("el fixture MTPLX confinado no contiene sus archivos de guarda")
            self.assertEqual(len(sitios), 1, "el fixture MTPLX debe tener un único entorno 3.0.0")
            openai = (sitios[0] / "server/openai.py").read_text(encoding="utf-8")
            self.assertIn('"text_preview":', openai)
            inicio = openai.index("def _safe_stdout_print")
            self.assertIn("builtins.print(", openai[inicio:inicio + 1500])
            flight_recorder = (sitios[0] / "server/flight_recorder.py").read_text(encoding="utf-8")
            self.assertIn("MTPLX_FLIGHT_TEXT", flight_recorder)

    def test_las_formulas_de_memoria_coinciden_con_el_fixture_mtplx(self):
        """La copia que calcula el tope por pack sigue el contrato aritmético del fixture MTPLX 3.0.0."""
        from gestor_modelos import lanzador_mtplx

        with _runtimes_mtplx_para_prueba() as raiz:
            if raiz is None:
                self.skipTest(os.environ.get("MTPLX_RUNTIME_READONLY_SKIP_REASON", "no hay fixture MTPLX confinado"))
            sitios = sorted(raiz.glob("mtplx/3.0.0/venv/lib/python*/site-packages/mtplx"))
            if not sitios:
                self.fail("el fixture MTPLX confinado no contiene las fórmulas de memoria")
            self.assertEqual(len(sitios), 1, "el fixture MTPLX debe tener un único entorno 3.0.0")
            margen = _funcion_mtplx(sitios[0] / "server/openai.py", "_resident_floor_margin_bytes")
            reserva = _funcion_mtplx(sitios[0] / "memory_plan.py", "system_reserve_bytes")

            ram_pruebas = {
                1, 8 * lanzador_mtplx.GIB, 24 * lanzador_mtplx.GIB, 64 * lanzador_mtplx.GIB,
                96 * lanzador_mtplx.GIB, 111 * lanzador_mtplx.GIB, 112 * lanzador_mtplx.GIB - 1,
                112 * lanzador_mtplx.GIB, 112 * lanzador_mtplx.GIB + 1, 128 * lanzador_mtplx.GIB - 1,
                128 * lanzador_mtplx.GIB, 128 * lanzador_mtplx.GIB + 1, 256 * lanzador_mtplx.GIB,
            }
            for ram_total_bytes in sorted(ram_pruebas):
                with self.subTest(ram_total_bytes=ram_total_bytes):
                    plan = lanzador_mtplx.plan_memoria_qwen4(1, ram_total_bytes)
                    self.assertIsNotNone(plan)
                    self.assertEqual(plan["margen_residente_bytes"],
                                     _resultado_funcion_mtplx(margen, ram_total_bytes))
                    self.assertEqual(plan["reserva_sistema_bytes"],
                                     _resultado_funcion_mtplx(reserva, ram_total_bytes))

    def test_sitecustomize_redacta_en_el_python_de_mtplx(self):
        from gestor_modelos import lanzador_mtplx

        with tempfile.TemporaryDirectory(prefix="mtplx-privacidad-", dir=rutas.NVME_PRUEBAS) as temporal:
            hub = os.path.join(temporal, "hf")
            home = os.path.join(temporal, "home")
            os.makedirs(home, mode=0o700)
            funciones = _funciones_servidor()
            funciones["PRIVACIDAD_MTPLX"] = str(PRIVACIDAD_MTPLX)
            with mock.patch.object(lanzador_mtplx.rutas, "HF_HUB", hub), \
                    mock.patch.object(lanzador_mtplx.rutas, "BRIDA_TMP", temporal), \
                    mock.patch.dict(os.environ, {"HOME": home, "TMPDIR": temporal, "PATH": "/usr/bin:/bin"}, clear=True):
                env = funciones["entorno_backend"]({
                    "motor": "mtplx", "entorno": {"HF_HUB_OFFLINE": "1", "HF_HOME": os.path.join(home, "cache"),
                                                      "MTPLX_REQUEST_LOG_CONTENT": "1"}
                })
            self.assertEqual(env["MTPLX_FLIGHT_TEXT"], "off")
            self.assertEqual(env["MTPLX_REQUEST_LOG_CONTENT"], "0")
            self.assertNotIn("HF_HUB_OFFLINE", env)
            self.assertEqual(env["HF_HOME"], os.path.join(temporal, "mtplx", "hf-home"))
            for clave in ("HF_HUB_CACHE", "HUGGINGFACE_HUB_CACHE", "TRANSFORMERS_CACHE"):
                self.assertEqual(env[clave], hub)
            self.assertNotEqual(os.path.realpath(env["HF_HUB_CACHE"]), os.path.realpath(os.path.join(home, ".cache")))
            for clave in ("HF_HOME", "HF_XET_CACHE", "HF_ASSETS_CACHE", "XDG_CACHE_HOME", "TMPDIR", "TMP", "TEMP"):
                self.assertEqual(os.path.commonpath((temporal, env[clave])), temporal)
            codigo = ("import builtins, json, sys; builtins.print(json.dumps({'event': 'mtplx_openai_generation', "
                      "'tok_s': 1.0, 'text_preview': 'canario privado'}, ensure_ascii=False), flush=True); "
                      "print('diagnóstico', file=sys.stderr)")
            r = subprocess.run([sys.executable, "-B", "-P", "-c", codigo], env=env, capture_output=True, text=True,
                               timeout=30, cwd=temporal)
            self.assertEqual(json.loads(r.stdout)["text_preview"], "[redactado]")
            self.assertIn("diagnóstico", r.stderr)

    def test_los_demas_motores_no_cambian_de_entorno(self):
        env = _funciones_servidor()["entorno_backend"]({"motor": "llamacpp", "entorno": {"LLAMA_OFFLINE": "1"}})
        self.assertNotIn("MTPLX_FLIGHT_TEXT", env)
        self.assertEqual(env.get("PYTHONPATH"), os.environ.get("PYTHONPATH"))

    def test_sonda_exige_contenido_literal_desactivado(self):
        from gestor_modelos import sondas

        with mock.patch.object(sondas.subprocess, "run", return_value=type("Salida", (), {"stdout": b"4321\n"})()), \
                mock.patch.object(sondas, "salida_ps_pid",
                                  return_value="MTPLX_FLIGHT_TEXT=off privacidad_mtplx MTPLX_REQUEST_LOG_CONTENT=0"):
            self.assertTrue(sondas._arranco_con_privacidad("mtplx", 8891))
        with mock.patch.object(sondas.subprocess, "run", return_value=type("Salida", (), {"stdout": b"4321\n"})()), \
                mock.patch.object(sondas, "salida_ps_pid",
                                  return_value="MTPLX_FLIGHT_TEXT=off privacidad_mtplx MTPLX_REQUEST_LOG_CONTENT=1"):
            self.assertFalse(sondas._arranco_con_privacidad("mtplx", 8891))
        with mock.patch.object(sondas.subprocess, "run", return_value=type("Salida", (), {"stdout": b"4321\n"})()), \
                mock.patch.object(sondas, "salida_ps_pid", return_value="MTPLX_FLIGHT_TEXT=off privacidad_mtplx"):
            self.assertFalse(sondas._arranco_con_privacidad("mtplx", 8891))


FALSO_MLX_SERVE = ("echo '  POST /v1/chat/completions (2 msgs, max_tokens=8)'; echo '  > \"canario privado\"'; "
                   "echo '  prompt=13 tokens, max_gen=8, ctx=65536'; echo 'error de prueba' >&2")


class TestFiltroMlxServe(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="privacidad-filtro-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(self.tmp.cleanup)

    def _esperar(self, ruta: str, texto: bytes) -> bytes:
        for _ in range(100):
            datos = open(ruta, "rb").read()
            if texto in datos:
                return datos
            time.sleep(0.05)
        return open(ruta, "rb").read()

    def test_camino_del_gestor(self):
        f = _funciones_servidor()
        ruta = os.path.join(self.tmp.name, "backend.log")
        with open(ruta, "a") as logf:
            p = f["popen_backend"](["/bin/sh", "-c", FALSO_MLX_SERVE], {"motor": "mlx-serve"}, logf)
        p.wait(timeout=10)
        datos = self._esperar(ruta, b"error de prueba")
        self.assertNotIn(b"canario", datos)
        self.assertIn(b'  > "[redactado]"', datos)
        self.assertIn(b"prompt=13 tokens", datos)

    def test_camino_de_los_servicios_exec(self):
        """exec_backend sustituye al proceso: se prueba en un hijo cuya salida es un fichero, como con launchd."""
        hijo = ("import os, subprocess, sys, ast; sys.path.insert(0, sys.argv[5]); from gestor_modelos import rutas; "
                "ns = {'os': os, 'sys': sys, 'subprocess': subprocess, 'rutas': rutas, 'H': sys.argv[2], "
                "'LIB': sys.argv[5]}; "
                "src = open(sys.argv[1], encoding='utf-8').read()\n"
                "for n in ast.parse(src).body:\n"
                "    nombres = {n.name} if isinstance(n, ast.FunctionDef) else {t.id for t in getattr(n, 'targets', []) "
                "if isinstance(t, ast.Name)}\n"
                "    if nombres & {'PRIVACIDAD_MTPLX', 'FILTRO_PRIVACIDAD', 'MOTORES_CON_FILTRO', 'entorno_backend', "
                "'exec_backend'}: exec(compile(ast.Module([n], []), 'mcode-servidor', 'exec'), ns)\n"
                "ns['FILTRO_PRIVACIDAD'] = [sys.executable, '-I', sys.argv[4], '--filtro']\n"
                "ns['exec_backend'](['/bin/sh', '-c', sys.argv[3]], {'motor': 'mlx-serve'})")
        ruta = os.path.join(self.tmp.name, "servicio.log")
        with open(ruta, "ab") as salida:
            p = subprocess.run([sys.executable, "-c", hijo, entorno.fuente_servidor("lanzamiento"), H,
                                FALSO_MLX_SERVE, FILTRO, str(BACKEND)],
                               stdout=salida, stderr=salida, timeout=20)
        self.assertEqual(p.returncode, 0)
        datos = self._esperar(ruta, b"error de prueba")
        self.assertNotIn(b"canario", datos)
        self.assertIn(b'  > "[redactado]"', datos)
        self.assertIn(b"error de prueba", datos)

    def test_exec_backend_muestra_error_si_cache_sale_temporal(self):
        """El servicio devuelve el motivo controlado y exit 2, sin iniciar el motor ni dejar traceback."""
        with tempfile.TemporaryDirectory(prefix="exec-mtplx-cache-", dir=rutas.NVME_PRUEBAS) as temporal:
            raiz = Path(temporal)
            temporal_hijo = raiz / "tmp-hijo"
            casa = raiz / "home-hijo"
            sandbox = temporal_hijo / "pruebas-gestor" / "unidad"
            fuera = raiz / "fuera-del-temporal"
            (temporal_hijo / "mtplx").mkdir(parents=True)
            casa.mkdir()
            sandbox.mkdir(parents=True)
            fuera.mkdir()
            (temporal_hijo / "mtplx" / "hf-home").symlink_to(fuera, target_is_directory=True)
            codigo = (
                "import os; from gestor_modelos import rutas; "
                "from gestor_modelos.pruebas.test_privacidad import _funciones_servidor; "
                "rutas.cwd_seguro = lambda: os.environ['HOME']; "
                "_funciones_servidor()['exec_backend'](['/bin/true'], {'motor': 'mtplx'})"
            )
            entorno_hijo = {
                "BRIDA_TMP": str(temporal_hijo),
                "GESTOR_LIB": str(BACKEND),
                "GESTOR_PRUEBA": str(sandbox),
                "HOME": str(casa),
                "LANG": "en_US.UTF-8",
                "PATH": "/usr/bin:/bin",
                "PYTHONPATH": str(BACKEND),
                "PYTHONDONTWRITEBYTECODE": "1",
                "TMPDIR": str(temporal_hijo),
            }
            resultado = subprocess.run([sys.executable, "-B", "-c", codigo], cwd=temporal,
                                       env=entorno_hijo, capture_output=True, text=True, timeout=20)
            self.assertEqual(resultado.returncode, 2, resultado.stderr)
            self.assertIn("las cachés de MTPLX deben quedarse dentro del temporal de la unidad", resultado.stderr)
            self.assertNotIn("Traceback", resultado.stderr)

    def test_el_filtro_ignora_sigterm_y_acaba_con_la_entrada(self):
        import signal
        p = subprocess.Popen([sys.executable, "-I", pv.__file__, "--filtro"], stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE)
        # Señal real de que el filtro arrancó y ya instaló su manejador: una línea y su salida leída antes de
        # mandar la señal (con una espera fija, el filtro puede no haber instalado el manejador todavía).
        p.stdin.write(b'  > "privado"\n')
        p.stdin.flush()
        self.assertEqual(p.stdout.readline(), b'  > "[redactado]"\n')
        p.send_signal(signal.SIGTERM)
        p.stdin.write(b'normal\n')
        p.stdin.close()
        self.assertEqual(p.stdout.read(), b'normal\n')
        self.assertEqual(p.wait(timeout=10), 0)

    def test_mlx_serve_ya_no_escribe_su_fichero(self):
        src = Path(entorno.fuente_servidor("ordenes_motor")).read_text(encoding="utf-8")
        self.assertIn('"--log-file", "off"', src)
        self.assertNotIn('"--log-file", f"{H}/.minimax/mlx-serve.log"', src)


if __name__ == "__main__":
    unittest.main()
