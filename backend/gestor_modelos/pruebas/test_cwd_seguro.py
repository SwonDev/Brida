"""Aísla cwd de procesos y bloquea la importación de módulos plantados."""
from __future__ import annotations

import ast
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import codigo_modelo, rutas
from gestor_modelos.pruebas import entorno

# Las exclusiones ya no son por archivo entero. Un lanzamiento legítimo que ninguna regla alcanza (su
# cwd privado lo fija un auxiliar, o necesita un intérprete anterior a 3.11 que rechaza -P) lleva el
# marcador «# guarda-cwd: motivo» en su propia línea, y solo donde haga falta de verdad. Los lanzadores
# que no son Python (bash) se cubren línea a línea: «-m» entrecomillado y «-c» del intérprete sin -P/-I.
# Cabezas de lista que son intérpretes de Python aunque el AST no pueda demostrarlo (parámetros o
# variables de bucle). Lista blanca explícita por (archivo, función), cada entrada con su motivo; fuera
# de ella, una cabeza no reconocida (binario de llama.cpp, ollama…) no se marca: su «-m»/«-c» es
# argumento de ese binario, no de Python.
MARCA_GUARDA = re.compile(r"#\s*guarda-cwd:\s*\S")
PATRON_PYTHON_M = re.compile(r"(?:sys\.executable|\bpython\b|\bpython3\b)[^\n]*?['\"]-m['\"]")
# Entre el intérprete y «-c» solo pueden ir opciones: «python3 script.py -c …» no es un lanzamiento.
PATRON_PYTHON_C = re.compile(r"(?:sys\.executable|\bpython(?:3(?:\.\d+)?)?\b)(?:\s+-[A-Za-z]+)*\s+-c\s")
PATRON_AISLAMIENTO = re.compile(r"(?:^|\s)-[PI](?:\s|$)")
CABEZAS_PYTHON_EXPLICITAS: dict[tuple[str, str | None], frozenset[str]] = {
    # El binario de los motores dedicados de humo es su .venv/bin/python (motores.json).
    ("gestor_modelos/humo_motores.py", "_rapid_mlx"): frozenset({"binario"}),
    ("gestor_modelos/humo_motores.py", "_seed_vc"): frozenset({"binario"}),
    ("gestor_modelos/humo_motores.py", "_haru"): frozenset({"binario"}),
    ("gestor_modelos/humo_motores.py", "_idol"): frozenset({"binario"}),
    ("gestor_modelos/humo_motores.py", "_acestep"): frozenset({"binario"}),
    # py = sys.executable de los canarios de la guardia.
    ("gestor_modelos/guarda_pruebas.py", "_verificar_canarios"): frozenset({"py"}),
    # cand recorre los intérpretes candidatos de la sonda de mlx_lm.
    ("bin/mcode-servidor", "_python_con_mlx"): frozenset({"cand"}),
}


def _es_cabeza_python(nodo: ast.AST, explicitas: frozenset[str] = frozenset()) -> bool:
    """¿El primer elemento de la lista es un intérprete de Python? sys.executable, una ruta cuyo nombre
    acaba en «python3.x» o un nombre que empieza por «python» — también dentro de un f-string (p.
    ej. f"{venv}/bin/python"): basta una parte constante cuyo nombre de archivo empiece por
    «python». Los binarios de motor (llama.cpp, git, sh, ioreg…) no casan: su «-m»/«-c» es un
    argumento de ellos, no de Python. `explicitas` son los nombres que CABEZAS_PYTHON_EXPLICITAS
    declara Python en este (archivo, función): binario, py y cand."""
    if isinstance(nodo, ast.Attribute):
        return nodo.attr == "executable" and isinstance(nodo.value, ast.Name) and nodo.value.id == "sys"
    if isinstance(nodo, ast.Constant) and isinstance(nodo.value, str):
        return os.path.basename(nodo.value).startswith("python")
    if isinstance(nodo, ast.JoinedStr):
        return any(isinstance(p, ast.Constant) and isinstance(p.value, str)
                   and os.path.basename(p.value).startswith("python") for p in nodo.values)
    return isinstance(nodo, ast.Name) and (nodo.id.startswith("python") or nodo.id in explicitas)


def _llama_cwd_seguro(nodo: ast.AST) -> bool:
    """¿La llamada es cwd_seguro() con cualquier prefijo (cwd_seguro(), rutas.cwd_seguro(),
    gestor_modelos.rutas.cwd_seguro())?"""
    func = nodo.func
    if isinstance(func, ast.Name):
        return func.id == "cwd_seguro"
    return isinstance(func, ast.Attribute) and func.attr == "cwd_seguro"


def _constantes_cwd_seguro(arbol: ast.Module) -> set[str]:
    """Nombres de constantes del módulo asignadas desde una llamada a cwd_seguro(): el «equivalente
    demostrado» que la guarda acepta como el mismo cwd privado."""
    nombres = set()
    for instr in arbol.body:
        if isinstance(instr, ast.Assign) and isinstance(instr.value, ast.Call) and _llama_cwd_seguro(instr.value):
            nombres.update(t.id for t in instr.targets if isinstance(t, ast.Name))
    return nombres


def _cwd_es_cwd_seguro(nodo: ast.AST, constantes: set[str]) -> bool:
    """¿El valor de un cwd= proviene de cwd_seguro()? Una llamada directa o una constante del módulo
    asignada desde esa llamada; cualquier otro valor (una ruta, un temporal, una variable) no cuenta
    como seguro."""
    if isinstance(nodo, ast.Call):
        return _llama_cwd_seguro(nodo)
    return isinstance(nodo, ast.Name) and nodo.id in constantes


def _funcion_de_cada_lista(arbol: ast.Module) -> dict[int, str | None]:
    """Para cada lista/tuple del árbol, el nombre de la función que la contiene (None fuera de
    función). La lista blanca explícita es por (archivo, función): la misma cabeza (`binario`) es el
    Python de un motor dedicado en la sonda de humo y un binario de compilador en otra función."""
    mapa: dict[int, str | None] = {}

    def visit(nodo: ast.AST, funcion: str | None) -> None:
        if isinstance(nodo, (ast.FunctionDef, ast.AsyncFunctionDef)):
            funcion = nodo.name
        for hijo in ast.iter_child_nodes(nodo):
            if isinstance(hijo, (ast.List, ast.Tuple)):
                mapa.setdefault(id(hijo), funcion)
            visit(hijo, funcion)

    visit(arbol, None)
    return mapa


def _lanzamientos_peligrosos(fuente: str, relativo: str | None = None) -> list[tuple[int, str]]:
    """Lanzamientos «-m»/«-c» con cabeza de intérprete Python que incumplen la guarda, como (línea,
    motivo). Detección por AST, no con regex de una línea: una lista que abarca varias líneas se
    analiza entera. Reglas:
    - todo «-m» literal debe salir de rutas.orden_python() (ninguna lista literal con «-m» de Python);
    - todo «-c» con cabeza Python sin -P/-I se marca SIEMPRE: ningún cwd= lo excusa;
    - un «-c» aislado cuyo cwd= no proviene de cwd_seguro() (ni de una constante equivalente
      demostrada) se marca: solo ese cwd cuenta como seguro;
    - la exención por marcador cubre los casos legítimos que ninguna regla alcanza, con su motivo
      en la línea del lanzamiento.
    `relativo` activa la lista blanca explícita de cabezas Python de ese archivo: binario, py y cand
    son Python aunque el AST no pueda demostrarlo."""
    arbol = ast.parse(fuente)
    lineas = fuente.splitlines()
    constantes_cwd = _constantes_cwd_seguro(arbol)
    funciones = _funcion_de_cada_lista(arbol)
    llamada_de: dict[int, ast.Call] = {}
    for nodo in ast.walk(arbol):
        if isinstance(nodo, ast.Call):
            for arg in nodo.args:
                if isinstance(arg, (ast.List, ast.Tuple)):
                    llamada_de.setdefault(id(arg), nodo)
    hallazgos = []
    for nodo in ast.walk(arbol):
        if not isinstance(nodo, (ast.List, ast.Tuple)) or not nodo.elts:
            continue
        explicitas = (CABEZAS_PYTHON_EXPLICITAS.get((relativo, funciones.get(id(nodo))), frozenset())
                      if relativo is not None else frozenset())
        if not _es_cabeza_python(nodo.elts[0], explicitas):
            continue
        constantes = {e.value for e in nodo.elts if isinstance(e, ast.Constant) and isinstance(e.value, str)}
        if any(MARCA_GUARDA.search(linea) for linea in lineas[nodo.lineno - 1:nodo.end_lineno]):
            continue
        if "-m" in constantes:
            # El runner propio de la suite fija PYTHONPATH=LIB y -P en el entorno aislado.
            if not (relativo == "gestor_modelos/suite_pruebas.py" and "-P" in constantes):
                hallazgos.append((nodo.lineno, "«-m» literal fuera de rutas.orden_python()"))
        elif "-c" in constantes:
            if "-P" not in constantes and "-I" not in constantes:
                hallazgos.append((nodo.lineno, "«-c» sin -P/-I (el cwd no lo excusa)"))
            else:
                llamada = llamada_de.get(id(nodo))
                cwd_kw = next((kw for kw in (llamada.keywords if llamada else []) if kw.arg == "cwd"), None)
                if cwd_kw is not None and not _cwd_es_cwd_seguro(cwd_kw.value, constantes_cwd):
                    hallazgos.append((nodo.lineno, "«-c» con cwd que no proviene de cwd_seguro()"))
    return hallazgos


def _hallazgos_shell(texto: str) -> list[tuple[int, str]]:
    """Lanzadores «-c»/«-m» de los ficheros que el AST no parsea (lanzadores sh/bash): la línea del
    intérprete con «-c» sin -P/-I, o «-m» entrecomillado. El marcador «# guarda-cwd: motivo» también
    los excusa."""
    hallazgos = []
    for numero, linea in enumerate(texto.splitlines(), 1):
        if MARCA_GUARDA.search(linea):
            continue
        if PATRON_PYTHON_M.search(linea):
            hallazgos.append((numero, "«-m» literal fuera de la utilidad"))
        elif PATRON_PYTHON_C.search(linea) and not PATRON_AISLAMIENTO.search(linea):
            hallazgos.append((numero, "«-c» sin -P/-I (el cwd no lo excusa)"))
    return hallazgos


class TestCwdSeguro(unittest.TestCase):
    def test_runner_suite_usa_P_y_pythonpath_de_la_lib(self):
        fuente = (Path(__file__).resolve().parents[1] / "suite_pruebas.py").read_text(encoding="utf-8")
        self.assertIn('env["PYTHONPATH"] = str(LIB)', fuente)
        self.assertIn('[sys.executable, "-P", "-m", "unittest"', fuente)
        self.assertNotRegex(fuente, r"guarda-cwd:")

    def setUp(self):
        self.brida_tmp_anterior = rutas.BRIDA_TMP
        os.makedirs(self.brida_tmp_anterior, exist_ok=True)
        self.temporal = tempfile.TemporaryDirectory(prefix="cwd-seguro-", dir=self.brida_tmp_anterior)
        rutas.BRIDA_TMP = self.temporal.name

    def tearDown(self):
        rutas.BRIDA_TMP = self.brida_tmp_anterior
        self.temporal.cleanup()

    def test_carpeta_privada_es_de_brida_y_0700(self):
        carpeta = rutas.cwd_seguro()
        info = os.stat(carpeta)
        self.assertEqual(info.st_uid, os.getuid())
        self.assertEqual(info.st_mode & 0o777, 0o700)
        self.assertEqual(carpeta, os.path.join(self.temporal.name, "cwd-seguro"))

    def _proceso_cwd(self, codigo: str):
        aislamiento = os.path.join(self.temporal.name, "pruebas-gestor", "aislamiento")
        nvme = os.path.join(aislamiento, "nvme")
        os.makedirs(nvme, exist_ok=True)
        lib = str(Path(__file__).resolve().parents[2])
        entorno = {
            "HOME": self.temporal.name,
            "PATH": os.defpath,
            "BRIDA_TMP": self.temporal.name,
            "GESTOR_PRUEBA": aislamiento,
            "GESTOR_PRUEBA_RAIZ": nvme,
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        return subprocess.run(
            [sys.executable, "-I", "-B", "-c", codigo, lib, nvme],
            cwd=self.temporal.name, env=entorno, capture_output=True, text=True, timeout=30,
        )

    def test_dentro_de_la_app_los_temporales_van_a_la_cache_de_la_persona(self):
        """Una carpeta creada dentro de `Brida.app` rompe su firma y falla si la app es de solo lectura."""
        dentro = "/Applications/Brida.app/Contents/Resources/backend/gestor_modelos/rutas.py"
        sin_tmp = {k: v for k, v in os.environ.items() if k != "BRIDA_TMP"} | {"HOME": "/casa"}
        with mock.patch.dict(os.environ, sin_tmp, clear=True), mock.patch.object(rutas, "__file__", dentro):
            self.assertEqual(rutas._raiz_tmp_de_desarrollo(), "/casa/Library/Caches/Brida/tmp")

    def test_carpeta_creada_se_limpia_al_salir(self):
        codigo = (
            "import os,sys; sys.path.insert(0,sys.argv[1]); "
            "from gestor_modelos import rutas; "
            "assert os.path.realpath(rutas.NVME)==os.path.realpath(sys.argv[2]); "
            "carpeta=rutas.cwd_seguro(); os.chdir(carpeta)"
        )
        resultado = self._proceso_cwd(codigo)
        self.assertEqual(resultado.returncode, 0, resultado.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.temporal.name, "cwd-seguro")))

    def test_no_limpia_carpeta_preexistente_ni_con_contenido(self):
        carpeta = os.path.join(self.temporal.name, "cwd-seguro")
        os.mkdir(carpeta, 0o700)
        resultado = self._proceso_cwd(
            "import sys; sys.path.insert(0,sys.argv[1]); "
            "from gestor_modelos import rutas; rutas.cwd_seguro()"
        )
        self.assertEqual(resultado.returncode, 0, resultado.stderr)
        self.assertTrue(os.path.isdir(carpeta))
        os.rmdir(carpeta)

        resultado = self._proceso_cwd(
            "import os,sys; sys.path.insert(0,sys.argv[1]); "
            "from gestor_modelos import rutas; carpeta=rutas.cwd_seguro(); "
            "open(os.path.join(carpeta,'archivo'),'w').close()"
        )
        self.assertEqual(resultado.returncode, 0, resultado.stderr)
        self.assertTrue(os.path.isfile(os.path.join(carpeta, "archivo")))

    def test_rechaza_carpeta_preplantada_o_permisos_amplios(self):
        carpeta = os.path.join(self.temporal.name, "cwd-seguro")
        for permisos in (0o755, 0o500):
            os.mkdir(carpeta, 0o700)
            os.chmod(carpeta, permisos)   # La máscara de creación del proceso puede quitar los permisos que se prueban.
            self.assertEqual(os.stat(carpeta).st_mode & 0o777, permisos)
            with self.assertRaisesRegex(RuntimeError, "no es privado"):
                rutas.cwd_seguro()
            os.rmdir(carpeta)

    def test_orden_python_usa_la_opcion_de_aislamiento_disponible(self):
        orden = rutas.orden_python("gestor_modelos.pruebas.test_cwd_seguro", "--sonda")
        if sys.version_info >= (3, 11):
            self.assertEqual(orden[1:4], ["-P", "-B", "-m"])
        else:
            self.assertEqual(orden[1:4], ["-I", "-B", "-c"])
            self.assertIn("runpy.run_module", orden[4])

    def test_fallback_aislado_funciona_sin_python_path(self):
        version_original = rutas.sys.version_info
        rutas.sys.version_info = (3, 10)
        try:
            orden = rutas.orden_python("gestor_modelos.pruebas.test_cwd_seguro", "--sonda")
        finally:
            rutas.sys.version_info = version_original

        cwd = os.path.join(self.temporal.name, "cwd-antiguo-fallback")
        os.makedirs(cwd, mode=0o700)
        trampa = os.path.join(cwd, "select.py")
        Path(trampa).write_text("raise RuntimeError('módulo plantado')\n", encoding="utf-8")
        entorno = {
            "HOME": self.temporal.name,
            "PATH": os.defpath,
            "BRIDA_TMP": self.temporal.name,
            "PYTHONPATH": cwd,
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        # -B: el fallback de -I ignora PYTHONDONTWRITEBYTECODE y no debe dejar .pyc en el árbol bajo prueba.
        orden_sin_pyc = [orden[0], "-B", *orden[1:]] if "-I" in orden else orden
        resultado = subprocess.run(orden_sin_pyc, cwd=cwd, env=entorno, capture_output=True, text=True, timeout=30)
        self.assertEqual(resultado.returncode, 0, resultado.stderr)
        self.assertNotEqual(os.path.realpath(resultado.stdout.strip()), os.path.realpath(trampa))

    def test_select_plantado_no_se_importa_en_ninguno_de_los_cwd(self):
        raiz = Path(__file__).resolve().parents[2]
        lib_instalada = os.path.join(self.temporal.name, "instalada", "lib")
        os.makedirs(lib_instalada, mode=0o700)
        shutil.copytree(
            raiz / "gestor_modelos",
            Path(lib_instalada) / "gestor_modelos",
            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"),
        )
        disposiciones = (("repositorio", str(raiz)), ("instalada simulada", lib_instalada))
        for nombre, lib in disposiciones:
            entorno = {
                "HOME": self.temporal.name,
                "PATH": os.defpath,
                "BRIDA_TMP": self.temporal.name,
                "PYTHONPATH": lib,
                "PYTHONDONTWRITEBYTECODE": "1",
                "LANG": "C.UTF-8",
            }
            # Simula el /private/tmp anterior dentro del temporal propio; no escribe en /tmp real.
            cwd_antiguo = os.path.join(self.temporal.name, f"cwd-antiguo-{nombre.replace(' ', '-')}")
            os.makedirs(cwd_antiguo, mode=0o700, exist_ok=True)

            # Consulta la utilidad de la disposición bajo prueba, también en la copia instalada.
            sonda_orden = (
                "import json,sys; "
                f"sys.path.insert(0,{lib!r}); "
                "from gestor_modelos import rutas; "
                "print(json.dumps(rutas.orden_python('gestor_modelos.pruebas.test_cwd_seguro','--sonda')))"
            )
            consulta = subprocess.run(
                [sys.executable, "-I", "-B", "-c", sonda_orden], cwd=cwd_antiguo,
                env=entorno, capture_output=True, text=True, timeout=30,
            )
            self.assertEqual(consulta.returncode, 0, f"{nombre}: {consulta.stderr}")
            orden = json.loads(consulta.stdout)

            sonda_cwd = (
                "import os,sys; "
                f"sys.path.insert(0,{lib!r}); "
                "from gestor_modelos import rutas; "
                "print(os.path.realpath(rutas.__file__)); print(rutas.cwd_seguro())"
            )
            creado = subprocess.run(
                [sys.executable, "-I", "-B", "-c", sonda_cwd], cwd=cwd_antiguo,
                env=entorno, capture_output=True, text=True, timeout=30,
            )
            self.assertEqual(creado.returncode, 0, f"{nombre}: {creado.stderr}")
            ruta_modulo, cwd_nuevo = creado.stdout.splitlines()
            self.assertTrue(os.path.realpath(ruta_modulo).startswith(os.path.realpath(lib)))
            self.assertEqual(os.path.realpath(cwd_nuevo), os.path.realpath(os.path.join(self.temporal.name, "cwd-seguro")))
            os.makedirs(cwd_nuevo, mode=0o700, exist_ok=True)

            for cwd in (cwd_antiguo, cwd_nuevo):
                trampa = os.path.join(cwd, "select.py")
                Path(trampa).write_text("raise RuntimeError('módulo plantado')\n", encoding="utf-8")
                resultado = subprocess.run(
                    orden, cwd=cwd, env=entorno, capture_output=True, text=True, timeout=30
                )
                self.assertEqual(resultado.returncode, 0, f"{nombre}, cwd={cwd}: {resultado.stderr}")
                importado = os.path.realpath(resultado.stdout.strip())
                self.assertNotEqual(importado, os.path.realpath(trampa), nombre)
                os.unlink(trampa)

    def test_guarda_no_permite_cwd_temporal_publico_en_backend(self):
        backend = Path(__file__).resolve().parents[2]
        patron = re.compile(r"cwd\s*=\s*['\"]/(?:private/)?tmp(?:['\"]|/)")
        hallazgos = []
        for raiz, dirs, archivos in os.walk(backend):
            dirs[:] = [d for d in dirs if d != "__pycache__"]
            for archivo in archivos:
                ruta = Path(raiz, archivo)
                if "pruebas" in ruta.parts:
                    continue
                try:
                    texto = ruta.read_text(encoding="utf-8")
                except (UnicodeDecodeError, OSError):
                    continue
                if patron.search(texto):
                    hallazgos.append(str(ruta.relative_to(backend)))
        self.assertEqual(hallazgos, [])

    def test_orden_python_respeta_el_interprete_dado(self):
        """Los lanzamientos de runtimes dedicados pasan la utilidad con su intérprete; la orden
        sigue aislada del cwd."""
        orden = rutas.orden_python("mlx_audio.server", "--host", "127.0.0.1", interprete="/runtime/python")
        self.assertEqual(orden[0], "/runtime/python")
        if sys.version_info >= (3, 11):
            self.assertEqual(orden[1:3], ["-P", "-m"])
        else:
            self.assertEqual(orden[1:3], ["-I", "-c"])
            self.assertIn("runpy.run_module", orden[3])

    def test_guarda_no_hay_lanzamientos_python_fuera_de_la_utilidad(self):
        """Todo «python -m» de producción sale de rutas.orden_python(), todo «python -c» con cabeza de
        intérprete lleva -P/-I (ningún cwd lo excusa) y todo cwd= de un «-c» proviene de cwd_seguro() o de
        su constante equivalente. Detección por AST (una lista en varias líneas se analiza entera); los
        casos legítimos llevan «# guarda-cwd: motivo» en su línea. Los archivos que no son Python
        (lanzadores bash) se analizan línea a línea: «-m» entrecomillado y «-c» del intérprete sin -P/-I. La
        lista blanca explícita de cabezas Python (binario, py, cand) se activa por archivo."""
        backend = Path(__file__).resolve().parents[2]
        hallazgos = []
        for raiz, dirs, archivos in os.walk(backend):
            dirs[:] = [d for d in dirs if d != "__pycache__"]
            for archivo in archivos:
                ruta_archivo = Path(raiz, archivo)
                if "pruebas" in ruta_archivo.parts or ruta_archivo.suffix == ".rs":   # lo de Rust lo miran sus pruebas
                    continue
                relativo = str(ruta_archivo.relative_to(backend))
                try:
                    texto = ruta_archivo.read_text(encoding="utf-8")
                except (UnicodeDecodeError, OSError):
                    continue
                try:
                    for numero, motivo in _lanzamientos_peligrosos(texto, relativo=relativo):
                        hallazgos.append(f"{relativo}:{numero} {motivo}")
                except SyntaxError:
                    for numero, motivo in _hallazgos_shell(texto):
                        hallazgos.append(f"{relativo}:{numero} {motivo}")
        self.assertEqual(hallazgos, [])

    def test_guarda_detecta_c_sin_p_y_m_en_varias_lineas(self):
        """La guarda ve un «-c» nuevo sin -P y un «-m» partido en varias líneas de la lista; el
        marcador excusa y no marca a los binarios de motor. Ningún cwd excusa la falta de -P y
        solo un cwd de cwd_seguro() (o su constante equivalente) cuenta como seguro."""
        fuente_c = "import subprocess, sys\nsubprocess.run([sys.executable, '-c', 'import x'])\n"
        self.assertEqual(_lanzamientos_peligrosos(fuente_c), [(2, "«-c» sin -P/-I (el cwd no lo excusa)")])
        fuente_m = ("import subprocess, sys\n"
                    "subprocess.run([\n"
                    "    sys.executable,\n"
                    "    '-m',\n"
                    "    'mi_modulo',\n"
                    "])\n")
        hallazgos = _lanzamientos_peligrosos(fuente_m)
        self.assertEqual(len(hallazgos), 1)
        self.assertEqual(hallazgos[0][1], "«-m» literal fuera de rutas.orden_python()")
        self.assertIn(hallazgos[0][0], range(2, 7))   # la lista abarca las líneas 2-6
        # Un «-c» sin -P se marca con cualquier cwd, privado o no.
        self.assertEqual(_lanzamientos_peligrosos(
            "subprocess.run([sys.executable, '-c', 'import os'], cwd='/tmp/invitado/proyecto')"),
            [(1, "«-c» sin -P/-I (el cwd no lo excusa)")])
        self.assertEqual(_lanzamientos_peligrosos(
            "subprocess.run([sys.executable, '-c', 'import os'], cwd=rutas.cwd_seguro())"),
            [(1, "«-c» sin -P/-I (el cwd no lo excusa)")])
        # Con -P o -I el «-c» no se marca; el marcador excusa ambos.
        self.assertEqual(_lanzamientos_peligrosos("subprocess.run([sys.executable, '-P', '-c', 'x'])"), [])
        self.assertEqual(_lanzamientos_peligrosos(
            "subprocess.run([sys.executable, '-c', 'x'])  # guarda-cwd: motivo de prueba\n"), [])
        # Solo un cwd de cwd_seguro() (o su constante equivalente) cuenta como seguro.
        self.assertEqual(_lanzamientos_peligrosos(
            "subprocess.run([sys.executable, '-P', '-c', 'x'], cwd=rutas.cwd_seguro())"), [])
        self.assertEqual(_lanzamientos_peligrosos(
            "_CWD = rutas.cwd_seguro()\n"
            "subprocess.run([sys.executable, '-P', '-c', 'x'], cwd=_CWD)\n"), [])
        self.assertEqual(_lanzamientos_peligrosos(
            "subprocess.run([sys.executable, '-P', '-c', 'x'], cwd='/tmp')"),
            [(1, "«-c» con cwd que no proviene de cwd_seguro()")])
        self.assertEqual(_lanzamientos_peligrosos(
            "subprocess.run([sys.executable, '-I', '-c', 'x'], cwd=base)"),
            [(1, "«-c» con cwd que no proviene de cwd_seguro()")])
        # La cabeza de un f-string también se ve.
        self.assertEqual(_lanzamientos_peligrosos(
            "subprocess.run([f'{venv}/bin/python', '-c', 'x'])"),
            [(1, "«-c» sin -P/-I (el cwd no lo excusa)")])
        self.assertEqual(_lanzamientos_peligrosos(
            "subprocess.run([f'{venv}/bin/python', '-P', '-c', 'x'], cwd=rutas.cwd_seguro())"), [])
        # Un binario de motor con «-m» (la ruta de los pesos) no es un lanzamiento de Python.
        self.assertEqual(_lanzamientos_peligrosos("subprocess.run([binario, '-m', ruta_pesos])"), [])

    def test_guarda_ve_binario_como_python_en_las_sondas_de_humo(self):
        """En las sondas de humo de los motores dedicados el `binario` es su .venv/bin/python; la
        lista blanca explícita (archivo, función) lo ve: un «-m» literal y un «-c» sin -P se
        marcan. Fuera del sitio declarado esa cabeza no se marca (el «-m» de llama.cpp es la ruta
        de los pesos, no un lanzamiento de Python)."""
        fuente = ("def _rapid_mlx(binario, raiz):\n"
                  "    subprocess.run([binario, '-m', 'rapid_mlx', 'version'])\n")
        self.assertEqual(_lanzamientos_peligrosos(fuente, relativo="gestor_modelos/humo_motores.py"),
                         [(2, "«-m» literal fuera de rutas.orden_python()")])
        self.assertEqual(_lanzamientos_peligrosos(fuente), [])
        self.assertEqual(_lanzamientos_peligrosos(fuente, relativo="gestor_modelos/otro.py"), [])
        self.assertEqual(_lanzamientos_peligrosos(
            fuente.replace("_rapid_mlx", "_llamacpp_prism"), relativo="gestor_modelos/humo_motores.py"), [])
        self.assertEqual(_lanzamientos_peligrosos(
            "def _seed_vc(binario, raiz):\n"
            "    subprocess.run([binario, '-c', 'import x'], cwd=base)\n", relativo="gestor_modelos/humo_motores.py"),
            [(2, "«-c» sin -P/-I (el cwd no lo excusa)")])
        self.assertEqual(_lanzamientos_peligrosos(
            "def _seed_vc(binario, raiz):\n"
            "    subprocess.run([binario, '-I', '-c', 'import x'], cwd=rutas.cwd_seguro())\n",
            relativo="gestor_modelos/humo_motores.py"), [])

    def test_guarda_ve_py_como_python_en_los_canarios(self):
        """`py = sys.executable` de los canarios de la guardia es Python; un «-c» sin -P se marca y
        con -P no."""
        fuente = ("def _verificar_canarios():\n"
                  "    py = sys.executable\n"
                  "    subprocess.run([py, '-c', 'import x'])\n")
        self.assertEqual(_lanzamientos_peligrosos(fuente, relativo="gestor_modelos/guarda_pruebas.py"),
                         [(3, "«-c» sin -P/-I (el cwd no lo excusa)")])
        self.assertEqual(_lanzamientos_peligrosos(fuente), [])
        self.assertEqual(_lanzamientos_peligrosos(
            fuente.replace("'-c'", "'-P', '-c'"), relativo="gestor_modelos/guarda_pruebas.py"), [])

    def test_guarda_ve_cand_como_python_en_la_sonda_de_mcode(self):
        """`cand` recorre intérpretes candidatos (uno es sys.executable); la lista blanca lo ve en
        `_python_con_mlx`, y un marcador con justificación lo excusa."""
        fuente = ("def _python_con_mlx():\n"
                  "    subprocess.run([cand, '-c', 'import mlx_lm'])\n")
        self.assertEqual(_lanzamientos_peligrosos(fuente, relativo="bin/mcode-servidor"),
                         [(2, "«-c» sin -P/-I (el cwd no lo excusa)")])
        self.assertEqual(_lanzamientos_peligrosos(fuente), [])
        self.assertEqual(_lanzamientos_peligrosos(
            fuente.replace("])", "])  # guarda-cwd: candidatos <3.11"), relativo="bin/mcode-servidor"), [])

    def test_guarda_shell_ve_un_python_c_sin_aislamiento(self):
        """Los lanzadores sh/bash que el AST no parsea se cubren línea a línea: «python3 -c» sin -P/-I
        se marca; con bandera de aislamiento o marcador no; un «-c» que no es opción del intérprete
        (python3 script.py -c …) tampoco."""
        self.assertEqual(_hallazgos_shell("python3 -c 'import json'\n"),
                         [(1, "«-c» sin -P/-I (el cwd no lo excusa)")])
        self.assertEqual(_hallazgos_shell("/opt/homebrew/bin/python3.12 -I -c 'import json'\n"), [])
        self.assertEqual(_hallazgos_shell("python3 -P -c 'import json'\n"), [])
        self.assertEqual(_hallazgos_shell("python3 -c 'import json'  # guarda-cwd: motivo\n"), [])
        self.assertEqual(_hallazgos_shell("python3 programa.py -c config\n"), [])
        self.assertEqual(_hallazgos_shell("python3 '-m' mi_modulo\n"),
                         [(1, "«-m» literal fuera de la utilidad")])

    def test_marcadores_de_exencion_tienen_justificacion_y_se_cuentan(self):
        """Un marcador de exención solo vale con justificación escrita de por qué no se puede, y la
        guarda lo cuenta: enumera todos los «# guarda-cwd: motivo» del backend (fuera de pruebas/)
        y exige que cuadren exactamente con la tabla. Un marcador nuevo sin documentar o un
        marcador quitado hace fallar esta prueba hasta actualizar la tabla: así no se acumulan ni
        se pierden en silencio."""
        backend = Path(__file__).resolve().parents[2]
        encontradas: dict[str, list[str]] = {}
        for raiz, dirs, archivos in os.walk(backend):
            dirs[:] = [d for d in dirs if d != "__pycache__"]
            for archivo in archivos:
                ruta = Path(raiz, archivo)
                if "pruebas" in ruta.parts:
                    continue
                try:
                    texto = ruta.read_text(encoding="utf-8")
                except (UnicodeDecodeError, OSError):
                    continue
                motivos = [m.group(1).strip() for m in re.finditer(r"#\s*guarda-cwd:\s*(.+)", texto)]
                if motivos:
                    encontradas[str(ruta.relative_to(backend))] = motivos
        self.assertEqual(encontradas, {
            "gestor_modelos/mlx_entornos.py": ["entornos descubiertos pueden ser <3.11 (rechazan -P); "
                                               "cwd_seguro() privado"],
        })

    def test_lanzar_runner_de_pruebas_pesadas_no_hereda_su_cwd(self):
        """El vigilante lanza la ventana con la utilidad (-P -m) y un cwd privado, no con «-m»
        sin aislar y cwd=HOME del usuario."""
        raiz = Path(__file__).resolve().parents[2]
        fuente = (raiz / "gestor_modelos" / "pruebas_pesadas.py").read_text(encoding="utf-8")
        nodo = next(n for n in ast.parse(fuente).body
                    if isinstance(n, ast.FunctionDef) and n.name == "lanzar_runner")
        llamados = []

        class PopenFalso:
            def __init__(self, orden, **kwargs):
                llamados.append((orden, kwargs))
                self.pid = 4242

        subprocess_falso = type("subprocess", (), {"Popen": PopenFalso, "DEVNULL": -3})
        ns = {"os": os, "sys": sys, "subprocess": subprocess_falso, "rutas": rutas,
              "DIR": self.temporal.name, "SALIDA_RUNNER": os.path.join(self.temporal.name, "runner.log"),
              "H": self.temporal.name, "log": lambda mensaje: None}
        exec(compile(ast.Module([nodo], []), "pruebas_pesadas", "exec"), ns)
        self.assertEqual(ns["lanzar_runner"](modo="--rescatar"), 4242)
        self.assertTrue(llamados)
        orden, kwargs = llamados[0]
        if sys.version_info >= (3, 11):
            self.assertEqual(orden[1:5], ["-P", "-B", "-m", "gestor_modelos.pruebas_pesadas"])
        else:
            self.assertEqual(orden[1:4], ["-I", "-B", "-c"])
            self.assertIn("gestor_modelos.pruebas_pesadas", orden[4])
        self.assertEqual(os.path.realpath(kwargs["cwd"]), os.path.realpath(rutas.cwd_seguro()))

    def test_primer_fotograma_de_generar_usa_P_y_cwd_privado(self):
        """La vista previa de vídeo (PyAV/Pillow del runtime) no hereda el cwd del generador y
        lleva -P."""
        raiz = Path(__file__).resolve().parents[2]
        fuente = (raiz / "gestor_modelos" / "generar_procesos.py").read_text(encoding="utf-8")
        nodo = next(n for n in ast.walk(ast.parse(fuente))
                    if isinstance(n, ast.FunctionDef) and n.name == "_primer_fotograma")
        llamados = []

        def run_falso(orden, **kwargs):
            llamados.append((orden, kwargs))
            return type("Resultado", (), {"returncode": 1})()

        subprocess_falso = type("subprocess", (), {"run": run_falso, "TimeoutExpired": subprocess.TimeoutExpired})
        ns = {"os": os, "subprocess": subprocess_falso, "rutas": rutas}
        exec(compile(ast.Module([nodo], []), "generar", "exec"), ns)
        destino = os.path.join(self.temporal.name, "previas", "primer-fotograma.jpg")
        self.assertIsNone(ns["_primer_fotograma"]("/runtime/python", "video.mp4", destino))
        self.assertTrue(llamados)
        orden, kwargs = llamados[0]
        self.assertIn("-P", orden)
        self.assertIn("-c", orden)
        self.assertEqual(os.path.realpath(kwargs["cwd"]), os.path.realpath(rutas.cwd_seguro()))

    def test_sonda_mlx_de_mcode_servidor_usa_cwd_privado(self):
        """La sonda de intérpretes con mlx_lm no hereda el cwd del servidor ni lo importa."""
        llamados = []

        def run_falso(orden, **kwargs):
            llamados.append((orden, kwargs))
            return subprocess.CompletedProcess(orden, 1)

        with mock.patch.object(codigo_modelo.subprocess, "run", run_falso):
            self.assertFalse(codigo_modelo.mlx_lm_pregunta("/runtime/python"))
        self.assertTrue(llamados)
        esperado = os.path.realpath(rutas.cwd_seguro())
        for orden, kwargs in llamados:
            self.assertEqual(os.path.realpath(kwargs["cwd"]), esperado)
            self.assertEqual(orden[1:3], ["-P", "-c"])

    def test_comando_pip_de_aceleracion_pasa_por_la_utilidad(self):
        """La creación del venv auxiliar y su pip salen de rutas.orden_python() y
        no heredan el cwd."""
        from gestor_modelos import aceleracion_applesilicon as aa
        auxiliar = os.path.join(self.temporal.name, "pip-aux")
        os.makedirs(os.path.join(auxiliar, "bin"), exist_ok=True)
        open(os.path.join(auxiliar, "bin", "python"), "wb").close()   # el venv ya existe: no se lanza nada
        orden = aa._comando_pip("/runtime/python", auxiliar)
        if sys.version_info >= (3, 11):
            self.assertEqual(orden[1:4], ["-P", "-m", "pip"])
        else:
            self.assertEqual(orden[1:3], ["-I", "-c"])
            self.assertIn("runpy.run_module", orden[3])
        self.assertEqual(orden[orden.index("--python") + 1], "/runtime/python")
        # Sin bin/python en el auxiliar: se lanza la creación del venv, aislada y con cwd privado.
        auxiliar2 = os.path.join(self.temporal.name, "pip-aux2")
        resultado_falso = type("Resultado", (), {"returncode": 0, "stderr": "", "stdout": ""})()
        with mock.patch.object(aa.subprocess, "run", return_value=resultado_falso) as run_falso:
            aa._comando_pip("/runtime/python", auxiliar2)
        self.assertTrue(run_falso.called)
        orden_venv = run_falso.call_args[0][0]
        kwargs = run_falso.call_args[1]
        if sys.version_info >= (3, 11):
            self.assertEqual(orden_venv[1:5], ["-P", "-m", "venv", auxiliar2])
        else:
            self.assertEqual(orden_venv[1:3], ["-I", "-c"])
        self.assertEqual(os.path.realpath(kwargs["cwd"]), os.path.realpath(rutas.cwd_seguro()))

    def test_exec_backend_del_servidor_no_hereda_su_cwd(self):
        """El servicio que sustituye al proceso se mueve a un cwd privado antes de execvpe; no
        hereda el directorio del lanzador (launchd o la app)."""
        fuente = Path(entorno.fuente_servidor("lanzamiento")).read_text(encoding="utf-8")
        nodo = next(n for n in ast.parse(fuente).body
                    if isinstance(n, ast.FunctionDef) and n.name == "exec_backend")
        cambios, ejecutados = [], []
        os_falso = type("os", (), {"chdir": lambda ruta: cambios.append(ruta),
                                   "execvpe": lambda archivo, argv, env: ejecutados.append((archivo, argv))})
        ns = {"os": os_falso, "sys": sys, "entorno_backend": lambda spec: {},
              "MOTORES_CON_FILTRO": set(), "FILTRO_PRIVACIDAD": ["/py", "-I", "/filtro.py", "--filtro"]}
        exec(compile(ast.Module([nodo], []), "mcode-servidor", "exec"), ns)
        ns["exec_backend"](["/py", "-m", "mlx_audio.server"], {"motor": "mlx-audio"})
        self.assertEqual(cambios, [os.path.realpath(rutas.cwd_seguro())])
        self.assertEqual(ejecutados, [("/py", ["/py", "-m", "mlx_audio.server"])])

    def test_popen_backend_del_servidor_no_hereda_su_cwd(self):
        """El Popen que mcode-servidor usa para arrancar backends fija cwd_seguro(); el
        backend no hereda el directorio de trabajo del servidor."""
        fuente = Path(entorno.fuente_servidor("lanzamiento")).read_text(encoding="utf-8")
        nodo = next(n for n in ast.parse(fuente).body
                    if isinstance(n, ast.FunctionDef) and n.name == "popen_backend")
        llamados = []

        class PopenFalso:
            def __init__(self, *args, **kwargs):
                llamados.append(kwargs)
                self.stdin = type("StdinFalso", (), {"close": lambda self: None})()

        subprocess_falso = type("subprocess", (), {"Popen": PopenFalso, "PIPE": -1, "STDOUT": -2})
        ns = {"subprocess": subprocess_falso, "entorno_backend": lambda spec: {},
              "MOTORES_CON_FILTRO": {"mlx-serve"}, "FILTRO_PRIVACIDAD": []}
        exec(compile(ast.Module([nodo], []), "mcode-servidor", "exec"), ns)

        esperado = os.path.realpath(rutas.cwd_seguro())
        ns["popen_backend"](["/py", "-m", "mlx_audio.server"], {"motor": "mlx-audio"}, None)
        ns["popen_backend"](["/py", "-m", "mlx_vlm.server"], {"motor": "mlx-serve"}, None)
        self.assertTrue(llamados)
        for kwargs in llamados:
            self.assertEqual(os.path.realpath(kwargs["cwd"]), esperado)

    def test_sonda_qlip_de_motor_mflux_usa_P_y_cwd_privado(self):
        """Lanzamiento extra: la sonda de qlip-mlx sale con -P y un cwd privado; quitarle el -P la
        deja sin aislar y esta prueba falla."""
        raiz = Path(__file__).resolve().parents[2]
        fuente = (raiz / "gestor_modelos" / "motor_mflux.py").read_text(encoding="utf-8")
        nodo = next(n for n in ast.parse(fuente).body
                    if isinstance(n, ast.FunctionDef) and n.name == "_sondar_qlip")
        llamados = []

        def run_falso(orden, **kwargs):
            llamados.append((orden, kwargs))
            return type("Resultado", (), {"returncode": 0, "stdout": "{}", "stderr": ""})()

        subprocess_falso = type("subprocess", (), {"run": run_falso, "DEVNULL": -3,
                                                  "TimeoutExpired": subprocess.TimeoutExpired})
        ns = {"subprocess": subprocess_falso, "rutas": rutas, "json": json, "SONDA_TIMEOUT_S": 30,
              "_SONDA_QLIP": "pass", "_entorno_sonda": lambda: {}}
        exec(compile(ast.Module([nodo], []), "motor_mflux", "exec"), ns)
        self.assertEqual(ns["_sondar_qlip"]("/runtime/python")["instalado"], False)
        self.assertTrue(llamados)
        orden, kwargs = llamados[0]
        self.assertIn("-P", orden)
        self.assertEqual(os.path.realpath(kwargs["cwd"]), os.path.realpath(rutas.cwd_seguro()))

    def test_versiones_y_torch_venv_de_aceleracion_usan_P_y_cwd_privado(self):
        """Lanzamientos extra: _versiones_venv y _torch_venv de ComfyUI salen con -P y cwd
        privado; quitarles el -P falla esta prueba."""
        from gestor_modelos import aceleracion_applesilicon as aa
        python = os.path.join(self.temporal.name, "comfyui-python")
        open(python, "wb").close()   # el venv ya existe: no se lanza la creación
        resultado_falso = type("Resultado", (), {"returncode": 0, "stderr": "", "stdout": "{}"})()
        with mock.patch.object(aa.subprocess, "run", return_value=resultado_falso) as run_falso:
            aa._versiones_venv(python)
            aa._torch_venv(python)
        self.assertEqual(run_falso.call_count, 2)
        esperado = os.path.realpath(rutas.cwd_seguro())
        for llamada in run_falso.call_args_list:
            orden, kwargs = llamada[0][0], llamada[1]
            self.assertIn("-P", orden)
            self.assertEqual(os.path.realpath(kwargs["cwd"]), esperado)

    def test_verificar_mlx_de_actualizaciones_elemento_usa_P_y_cwd_privado(self):
        """Lanzamiento extra: la verificación de mlx sale con -P y cwd privado; quitarle el -P
        falla esta prueba."""
        from gestor_modelos import actualizaciones_elemento as ae
        python = os.path.join(self.temporal.name, "mlx-python")
        open(python, "wb").close()
        resultado_falso = type("Resultado", (), {"returncode": 0, "stderr": "", "stdout": "1.2.3\n"})()
        with mock.patch("subprocess.run", return_value=resultado_falso) as run_falso:
            self.assertTrue(ae._verificar_mlx(python, "1.2.3"))
        self.assertTrue(run_falso.called)
        orden, kwargs = run_falso.call_args[0][0], run_falso.call_args[1]
        self.assertIn("-P", orden)
        self.assertEqual(os.path.realpath(kwargs["cwd"]), os.path.realpath(rutas.cwd_seguro()))

    def test_predescarga_del_adapter_loop_usa_P_y_cwd_privado(self):
        """Lanzamiento extra: la predescarga del adapter loop sale con -P y cwd privado; quitarle
        el -P falla esta prueba."""
        raiz = Path(__file__).resolve().parents[2]
        fuente = (raiz / "gestor_modelos" / "lanzador_rapid_mlx.py").read_text(encoding="utf-8")
        nodo = next(n for n in ast.parse(fuente).body
                    if isinstance(n, ast.FunctionDef) and n.name == "predescargar_adapter_loop")
        llamados = []

        def run_falso(orden, **kwargs):
            llamados.append((orden, kwargs))
            return type("Resultado", (), {"returncode": 1, "stderr": "falso", "stdout": ""})()

        carpeta = os.path.join(self.temporal.name, "adapter-loop")
        rutas_falsas = type("rutas", (), {"exigir_nvme": lambda: None, "cwd_seguro": rutas.cwd_seguro})
        ns = {"os": os, "rutas": rutas_falsas, "subprocess": type("subprocess", (), {"run": run_falso}),
              "motores": type("motores", (), {"binario_activo": lambda _m: "/runtime/python"}),
              "entorno_servidor": lambda: {}, "ADAPTER_REPO": "repo/falso",
              "ADAPTER_SUBDIR": "default_t{pases}", "MOTOR": "rapid-mlx", "LOOP_MAX": 10,
              "LOOP_RECOMENDADO": 5,
              "adapter_loop_bundle": lambda p: carpeta, "_adapter_completo": lambda c, p: False}
        exec(compile(ast.Module([nodo], []), "lanzador_rapid_mlx", "exec"), ns)
        with self.assertRaises(RuntimeError):
            ns["predescargar_adapter_loop"](1)
        self.assertTrue(llamados)
        orden, kwargs = llamados[0]
        self.assertIn("-P", orden)
        self.assertEqual(os.path.realpath(kwargs["cwd"]), os.path.realpath(rutas.cwd_seguro()))

    def test_verificar_de_megakernel_aisla_ambos_lanzamientos(self):
        """verificar() de megakernel-actualizar lanza la comprobación del sha256 del motor y el tope
        de memoria cableada con -P y cwd privado (antes la primera heredaba el cwd de la etapa y
        a la segunda ninguna prueba exigía su -P)."""
        raiz = Path(__file__).resolve().parents[2]
        servidor = Path(entorno.binarios(str(raiz))) / "megakernel-actualizar"
        fuente = servidor.read_text(encoding="utf-8")
        nodo = next(n for n in ast.parse(fuente).body
                    if isinstance(n, ast.FunctionDef) and n.name == "verificar")
        llamados = []

        def run_falso(orden, **kwargs):
            llamados.append((orden, kwargs))
            return type("Resultado", (), {"returncode": 0, "stderr": "", "stdout": "abcabc123 abc"})()

        subprocess_falso = type("subprocess", (), {"run": run_falso})
        ns = {"subprocess": subprocess_falso, "rutas": rutas, "MODELO_HF": "org/modelo",
              "MOTOR_REGISTRO": ("tarjeta", "motor"), "ENTORNO": {}}
        exec(compile(ast.Module([nodo], []), "megakernel-actualizar", "exec"), ns)
        ns["verificar"]("/carpeta-falsa")
        self.assertEqual(len(llamados), 2)
        esperado = os.path.realpath(rutas.cwd_seguro())
        for orden, kwargs in llamados:
            self.assertIn("-P", orden)
            self.assertEqual(os.path.realpath(kwargs["cwd"]), esperado)

    def test_consulta_sysconfig_de_megakernel_no_ejecuta_un_sysconfig_plantado(self):
        """Reproducido: la consulta de sysconfig del actualizador sale con -P y cwd privado; un
        sysconfig.py plantado en el cwd no se ejecuta. Estructura y comportamiento: la asignación
        real se ejecuta con el subprocess de verdad y un venv cuyo python es el intérprete de la
        suite."""
        raiz = Path(__file__).resolve().parents[2]
        servidor = Path(entorno.binarios(str(raiz))) / "megakernel-actualizar"
        fuente = servidor.read_text(encoding="utf-8")
        nodo = next(n for n in ast.parse(fuente).body
                    if isinstance(n, ast.FunctionDef) and n.name == "instalar_fijado")
        asignacion = next(n for n in ast.walk(nodo)
                          if isinstance(n, ast.Assign)
                          and any(isinstance(t, ast.Name) and t.id == "sitio" for t in n.targets))
        # Estructura: la lista lleva -P y un cwd= que proviene de cwd_seguro().
        run_call = asignacion.value.func.value.value    # …stdout.strip() → subprocess.run(...)
        lista = next(a for a in run_call.args if isinstance(a, (ast.List, ast.Tuple)))
        constantes = {e.value for e in lista.elts if isinstance(e, ast.Constant) and isinstance(e.value, str)}
        self.assertIn("-P", constantes)
        cwd_kw = next(kw for kw in run_call.keywords if kw.arg == "cwd")
        self.assertTrue(_cwd_es_cwd_seguro(cwd_kw.value, _constantes_cwd_seguro(ast.parse(fuente))))
        # Comportamiento: sysconfig.py plantado en el cwd privado no se ejecuta.
        venv = os.path.join(self.temporal.name, "venv-sysconfig")
        os.makedirs(os.path.join(venv, "bin"))
        os.symlink(sys.executable, os.path.join(venv, "bin", "python"))
        cwd = rutas.cwd_seguro()
        plantado = os.path.join(cwd, "sysconfig.py")
        Path(plantado).write_text(
            "import sys\n"
            "print('PLANTADO sysconfig.py ejecutado', file=sys.stderr)\n"
            "def get_paths(*args, **kwargs):\n"
            "    return {'purelib': '/x'}\n", encoding="utf-8")
        try:
            ns = {"subprocess": subprocess, "rutas": rutas, "venv": venv}
            exec(compile(ast.Module([asignacion], []), "megakernel-actualizar", "exec"), ns)
        finally:
            os.unlink(plantado)
        self.assertNotEqual(ns["sitio"], "/x")
        self.assertNotIn("PLANTADO", ns["sitio"])
        self.assertTrue(os.path.isdir(ns["sitio"]))

    def test_sonda_version_de_rapid_mlx_usa_P_y_cwd_privado(self):
        """La sonda de versión de rapid-mlx sale por rutas.orden_python con el Python del motor
        (binario) y cwd privado; quitar el aislamiento o el cwd privado hace fallar esta prueba.
        Estructura (la asignación real) y comportamiento (rapid_mlx.py plantado en el cwd no se
        importa con la orden real)."""
        raiz = Path(__file__).resolve().parents[2]
        fuente = (raiz / "gestor_modelos" / "humo_motores.py").read_text(encoding="utf-8")
        nodo = next(n for n in ast.parse(fuente).body
                    if isinstance(n, ast.FunctionDef) and n.name == "_rapid_mlx")
        asignacion = next(n for n in ast.walk(nodo)
                          if isinstance(n, ast.Assign)
                          and any(isinstance(t, ast.Name) and t.id == "version" for t in n.targets))
        # Estructura: subprocess.run(rutas.orden_python("rapid_mlx", "version", interprete=binario), …, cwd=cwd_seguro()).
        run_call = asignacion.value
        self.assertIsInstance(run_call, ast.Call)
        self.assertEqual(run_call.func.attr, "run")
        orden = run_call.args[0]
        self.assertIsInstance(orden, ast.Call)
        self.assertEqual(orden.func.attr, "orden_python")
        self.assertEqual([a.value for a in orden.args if isinstance(a, ast.Constant)][0], "rapid_mlx")
        interprete_kw = next(kw for kw in orden.keywords if kw.arg == "interprete")
        self.assertIsInstance(interprete_kw.value, ast.Name)
        self.assertEqual(interprete_kw.value.id, "binario")
        cwd_kw = next(kw for kw in run_call.keywords if kw.arg == "cwd")
        self.assertTrue(_cwd_es_cwd_seguro(cwd_kw.value, _constantes_cwd_seguro(ast.parse(fuente))))
        # Comportamiento: con el Python de la suite como binario del motor y rapid_mlx.py plantado
        # en el cwd privado, la orden real (con -P) no importa el plantado.
        cwd = rutas.cwd_seguro()
        plantado = os.path.join(cwd, "rapid_mlx.py")
        Path(plantado).write_text(
            "import os\nopen(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'marca'), 'w').write('plantado')\n",
            encoding="utf-8")
        try:
            ns = {"subprocess": subprocess, "rutas": rutas, "binario": sys.executable,
                  "env": {"PATH": os.defpath, "HOME": self.temporal.name, "PYTHONDONTWRITEBYTECODE": "1"}}
            exec(compile(ast.Module([asignacion], []), "humo_motores", "exec"), ns)
        finally:
            os.unlink(plantado)
        self.assertFalse(os.path.exists(os.path.join(cwd, "marca")),
                         "rapid_mlx.py plantado en el cwd se importó")

    def test_sincronizar_no_ejecuta_un_json_plantado_en_el_cwd(self):
        """El fragmento de raiz_modelos de modelos-sincronizar lanza con el intérprete que viaja con la
        orden y aislado del cwd; un json.py plantado en la carpeta de lanzamiento no se importa.
        Estructura (intérprete junto a la orden + bandera de aislamiento) y comportamiento (fragmento
        ejecutado de verdad con el paquete que está junto a la orden)."""
        raiz = Path(__file__).resolve().parents[2]
        script = (Path(entorno.binarios(str(raiz))) / "modelos-sincronizar").read_text(encoding="utf-8")
        lanzamiento = re.search(r"raiz_modelos\(\)\s*\{\s*(?P<interprete>\S+)\s*(?P<flags>(?:-\w+\s+)*?)-c\s+\"(?P<codigo>.*?)\"\s*2>",
                                script, re.S)
        self.assertIsNotNone(lanzamiento, "el lanzamiento de raiz_modelos no tiene la forma esperada")
        interprete = lanzamiento.group("interprete")
        flags = lanzamiento.group("flags").split()
        codigo = lanzamiento.group("codigo")
        self.assertEqual(interprete, '"$RAIZ_BACKEND/python-control"')
        self.assertTrue({"-P", "-I"} & set(flags), "el fragmento no se aísla del cwd")
        cwd = os.path.join(self.temporal.name, "cwd-sincronizar")
        os.makedirs(cwd, mode=0o700)
        Path(os.path.join(cwd, "json.py")).write_text(
            "import os\nopen(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'marca-json'), 'w').write('plantado')\n",
            encoding="utf-8")
        entorno_aislado = {"HOME": self.temporal.name, "PATH": os.defpath, "BRIDA_TMP": self.temporal.name,
                          "RAIZ_BACKEND": str(raiz)}
        resultado = subprocess.run([str(raiz / "python-control"), *flags, "-c", codigo], cwd=cwd, env=entorno_aislado,
                                   capture_output=True, text=True, timeout=60)
        # 3 y 4 son sus respuestas cuando el almacén no contesta o no está: depende de los discos de cada Mac.
        self.assertIn(resultado.returncode, (0, 3, 4), resultado.stderr)
        self.assertFalse(os.path.exists(os.path.join(cwd, "marca-json")),
                         "json.py plantado en el cwd de lanzamiento se importó")


def _sonda() -> None:
    import select
    # Hay intérpretes que lo llevan dentro y no tienen archivo que enseñar.
    print(os.path.realpath(getattr(select, "__file__", None) or f"/{select.__spec__.origin}"))


if __name__ == "__main__" and sys.argv[1:] == ["--sonda"]:
    _sonda()
