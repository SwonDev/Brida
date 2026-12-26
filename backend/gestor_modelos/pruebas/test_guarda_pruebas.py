"""Guardia de aislamiento: clasificación de escrituras, autocomprobación sobre señuelos y limpieza."""
from __future__ import annotations

import glob
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

from gestor_modelos import guarda_pruebas as guarda
from gestor_modelos import rutas


class ClasificarEscrituras(unittest.TestCase):
    """Una escritura registrada por el hook o el muestreo cuenta aunque ya no esté en la fotografía."""

    def setUp(self):
        self.ruta = os.path.join(guarda.CASA, ".cache", "guarda-test-efimera")

    def test_efimera_registrada_por_el_hook_es_de_la_suite(self):
        # Crear y borrar dentro del test: la diferencia de fotografías no la ve, el registro sí.
        res = guarda.clasificar(set(), {self.ruta}, set(), 0)
        self.assertIn(self.ruta, res["suite"])

    def test_efimera_muestreada_por_el_grupo_es_de_la_suite(self):
        res = guarda.clasificar(set(), set(), {self.ruta}, 0)
        self.assertIn(self.ruta, res["suite"])

    def test_cambio_sin_registro_ni_tenedor_no_es_de_la_suite(self):
        res = guarda.clasificar({self.ruta}, set(), set(), 0)
        self.assertNotIn(self.ruta, res["suite"])
        self.assertIn(self.ruta, res["no_atribuibles"])

    def test_ruta_excluida_no_cuenta_aunque_el_hook_la_registre(self):
        excluida = sorted(guarda.GUARDA_EXCLUIDAS)[0]
        res = guarda.clasificar({excluida}, {excluida}, {excluida}, 0)
        self.assertNotIn(excluida, res["suite"])
        self.assertNotIn(excluida, res["no_atribuibles"])


class MuestreoSoloEscrituras(unittest.TestCase):
    """La capa 2b cuenta lo que el grupo tiene abierto para escribir; leer un archivo vigilado no es escribirlo."""

    def _muestrear(self, modo):
        with tempfile.TemporaryDirectory(dir=_base_pruebas()) as d:
            d = os.path.realpath(d)
            ruta = os.path.join(d, "modelos-control")
            with open(ruta, "w") as f:
                f.write("x")
            codigo = f"import time\nf = open({ruta!r}, {modo!r})\nprint('listo', flush=True)\ntime.sleep(30)\n"
            p = subprocess.Popen([sys.executable, "-c", codigo], stdout=subprocess.PIPE, text=True, start_new_session=True)
            try:
                self.assertEqual(p.stdout.readline(), "listo\n", "el proceso de muestra no llegó a abrir el archivo")
                with mock.patch.object(guarda, "PREFIJOS", (d + os.sep,)):
                    return ruta, guarda.muestrear_grupo(p.pid)
            finally:
                p.kill()
                p.wait()
                p.stdout.close()

    def test_lectura_no_cuenta_como_escritura(self):
        ruta, muestreados = self._muestrear("r")
        self.assertNotIn(ruta, muestreados)

    def test_escritura_si_cuenta(self):
        ruta, muestreados = self._muestrear("a")
        self.assertIn(ruta, muestreados)


class SitecustomizeOriginal(unittest.TestCase):
    """El gancho sombrea sitecustomize de Homebrew: debe ejecutar el original, sin recursión."""

    def test_el_gancho_ejecuta_el_sitecustomize_que_sombrea(self):
        with tempfile.TemporaryDirectory(dir=_base_pruebas()) as d:
            d = os.path.realpath(d)
            hook = guarda.instalar_hook(d)
            origen = os.path.join(d, "original")
            os.makedirs(origen)
            marca = os.path.join(d, "marca.txt")
            with open(os.path.join(origen, "sitecustomize.py"), "w", encoding="utf-8") as f:
                f.write(f"open({marca!r}, 'w').write('origen')\n")
            env = dict(os.environ)
            env.pop("GESTOR_GUARDA_REGISTRO", None)
            env["PYTHONPATH"] = hook + os.pathsep + origen
            subprocess.run([sys.executable, "-c", "pass"], env=env, check=True, timeout=60)
            with open(marca, encoding="utf-8") as f:
                self.assertEqual(f.read(), "origen")


class AberturasEnVolumenes(unittest.TestCase):
    """El hook registra toda apertura bajo /Volumes y `aberturas_volumen` la lee para fallar."""

    def test_toda_apertura_bajo_volumes_queda_registrada(self):
        with tempfile.TemporaryDirectory(dir=_base_pruebas()) as d:
            d = os.path.realpath(d)
            hook = guarda.instalar_hook(d)
            registro = os.path.join(d, "registro.log")
            env = guarda.entorno_vigilado({"PYTHONPATH": ""}, hook, registro)
            r = subprocess.run([sys.executable, "-c",
                                "import contextlib, os\n"
                                "with contextlib.suppress(OSError):\n"
                                "    os.open('/Volumes/no-existe', os.O_RDONLY)\n"], env=env, capture_output=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(guarda.aberturas_volumen(registro), {"/Volumes/no-existe"})
            self.assertEqual(guarda.aberturas_volumen(os.path.join(d, "sin-registro")), set())

    def test_listar_o_escanear_bajo_volumes_tambien_queda_registrado(self):
        """No solo `open`: listar o escanear bajo /Volumes también lo delata la guardia."""
        with tempfile.TemporaryDirectory(dir=_base_pruebas()) as d:
            d = os.path.realpath(d)
            hook = guarda.instalar_hook(d)
            registro = os.path.join(d, "registro.log")
            env = guarda.entorno_vigilado({"PYTHONPATH": ""}, hook, registro)
            r = subprocess.run([sys.executable, "-c",
                                "import contextlib, os\n"
                                "for f in (os.listdir, lambda p: list(os.scandir(p))):\n"
                                "    with contextlib.suppress(OSError):\n"
                                "        f('/Volumes/no-existe')\n"], env=env, capture_output=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(guarda.aberturas_volumen(registro), {"/Volumes/no-existe"})

    def test_una_apertura_fuera_de_volumes_no_registra_volumen(self):
        with tempfile.TemporaryDirectory(dir=_base_pruebas()) as d:
            d = os.path.realpath(d)
            hook = guarda.instalar_hook(d)
            registro = os.path.join(d, "registro.log")
            env = guarda.entorno_vigilado({"PYTHONPATH": ""}, hook, registro)
            r = subprocess.run([sys.executable, "-c", f"open({d!r} + '/archivo.txt', 'w').write('x')"], env=env,
                               capture_output=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(guarda.aberturas_volumen(registro), set())


class LimpiezaCarpetaGuarda(unittest.TestCase):
    def test_borra_la_carpeta_de_trabajo_con_residuos(self):
        carpeta = tempfile.mkdtemp(prefix="guarda-test-", dir=_base_pruebas())
        with open(os.path.join(carpeta, "hook.py"), "w", encoding="utf-8") as f:
            f.write("x")
        guarda.borrar_carpeta_guarda(carpeta)
        self.assertFalse(os.path.exists(carpeta))


class LsofConPlazo(unittest.TestCase):
    """La guardia no se queda bloqueada si lsof no responde y permite inyectar el ejecutor."""

    def test_lsof_recibe_un_plazo_en_muestreo_y_atribucion(self):
        llamadas = []

        def ejecutar(argumentos, **opciones):
            llamadas.append((argumentos, opciones))
            return subprocess.CompletedProcess(argumentos, 0, stdout="", stderr="")

        with mock.patch.object(guarda, "_lsof", return_value="lsof"), \
                mock.patch.object(guarda, "_EJECUTOR_LSOF", side_effect=ejecutar):
            guarda.muestrear_grupo(123)
            guarda._tenedores(["/ruta/prueba"])
        self.assertEqual(len(llamadas), 2)
        self.assertTrue(all(opciones.get("timeout") == guarda._PLAZO_LSOF_S for _, opciones in llamadas))

    def test_timeout_de_lsof_falla_cerrado(self):
        timeout = subprocess.TimeoutExpired("lsof", guarda._PLAZO_LSOF_S)
        with mock.patch.object(guarda, "_lsof", return_value="lsof"), \
                mock.patch.object(guarda, "_EJECUTOR_LSOF", side_effect=timeout):
            with self.assertRaisesRegex(TimeoutError, "no respondió"):
                guarda.muestrear_grupo(123)

    def test_un_lsof_colgado_degrada_el_muestreo_y_la_atribucion_sin_fallar(self):
        """Con lsof colgado la suite sigue: el muestreo se detiene, la atribución se informa y nada se lanza."""
        timeout = subprocess.TimeoutExpired("lsof", guarda._PLAZO_LSOF_S)
        carpeta = tempfile.mkdtemp(prefix="lsof-colgado-", dir=_base_pruebas())
        self.addCleanup(shutil.rmtree, carpeta, True)
        pendiente = os.path.join(carpeta, "cambio-suelto")
        with open(pendiente, "w", encoding="utf-8") as f:
            f.write("x")
        with mock.patch.object(guarda, "_lsof", return_value="lsof"), \
                mock.patch.object(guarda, "_EJECUTOR_LSOF", side_effect=timeout):
            proc, pgid, mues = guarda.ejecutar_vigilado(
                [sys.executable, "-c", "import time; time.sleep(0.3)"], os.environ.copy(), carpeta, carpeta, "prueba")
            clasif = guarda.clasificar({pendiente}, set(), mues, pgid)
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(mues, set())
        self.assertTrue(clasif["degradado"])
        self.assertIn(pendiente, clasif["no_atribuibles"])
        self.assertEqual(clasif["suite"], [])


def _base_pruebas() -> str:
    """Carpeta de trabajo de estas pruebas: dentro de BRIDA_TMP, nunca el temporal del sistema ni el HOME real."""
    os.makedirs(rutas.BRIDA_TMP, exist_ok=True)
    return rutas.BRIDA_TMP


_SONDA_CASA_FALSA = '''\
import os, sys, types
sys.path.insert(0, sys.argv[1])
import pwd
_casa = sys.argv[2]
os.environ.pop("GESTOR_GUARDA_CASA", None)
pwd.getpwuid = lambda uid: types.SimpleNamespace(pw_dir=_casa)
from gestor_modelos import guarda_pruebas as guarda


def instantanea():
    """Nombres, inodos y mtimes de las raíces observadas y de los plist de preferencias; solo lectura."""
    foto = {}
    for raiz in guarda._raices(_casa):
        if not os.path.isdir(raiz) or os.path.islink(raiz):
            foto[raiz] = ("ausente",)
            continue
        st_raiz = os.lstat(raiz)
        foto[raiz] = ("d", st_raiz.st_ino, st_raiz.st_mtime_ns)
        for dp, dn, fn in os.walk(raiz, followlinks=False):
            for nombre in dn:
                ruta = os.path.join(dp, nombre)
                st = os.lstat(ruta)
                foto[ruta] = ("d", st.st_ino, st.st_mtime_ns)
            for nombre in fn:
                ruta = os.path.join(dp, nombre)
                st = os.lstat(ruta)
                foto[ruta] = (st.st_ino, st.st_mtime_ns)
    for ruta in guarda._glob_plist(_casa):
        st = os.lstat(ruta)
        foto[ruta] = (st.st_ino, st.st_mtime_ns)
    return foto


# Contenido propio en dos raíces observadas: si la guarda escribiera allí, la instantánea cambiaría.
for relativa in (".cache", ".config/brida"):
    ruta = os.path.join(_casa, relativa, "propio.txt")
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as f:
        f.write("propio")

# Canario antiguo de un PID muerto en una raíz observada: la guarda lo deja intacto (no barre ni borra en CASA).
import subprocess
_terminado = subprocess.Popen([sys.executable, "-c", "pass"])
_terminado.wait()
_pid_muerto = _terminado.pid
ruta = os.path.join(_casa, ".cache", f".canario-guarda-{_pid_muerto}-0a")
with open(ruta, "w", encoding="utf-8") as f:
    f.write("canario")

antes = instantanea()
carpeta = sys.argv[3]
hook_dir = guarda.instalar_hook(carpeta)
errores, avisos = guarda.verificar_canarios(carpeta, hook_dir)
if errores or avisos:
    print("FALLO-autocomprobacion:", errores, avisos)
    sys.exit(1)

# Ciclo de observación del runner: fotografía, proceso vigilado sin escrituras, fotografía y clasificación.
reg = os.path.join(carpeta, "ciclo.reg")
env = guarda.entorno_vigilado(guarda._base_env(_casa), hook_dir, reg)
antes_ciclo = guarda.fotografiar()
proc, pgid, mues = guarda.ejecutar_vigilado([sys.executable, "-P", "-c", "pass"], env, carpeta, carpeta, "ciclo")
despues_ciclo = guarda.fotografiar()
clasif = guarda.clasificar(guarda.cambios_entre(antes_ciclo, despues_ciclo), guarda.leer_registro(reg), mues, pgid)
guarda.borrar_registro(reg)
if proc.returncode != 0 or clasif["suite"]:
    print("FALLO-ciclo:", proc.returncode, clasif["suite"])
    sys.exit(1)

despues = instantanea()
if antes != despues:
    print("FALLO-instantanea:")
    for clave in sorted(set(antes) | set(despues)):
        if antes.get(clave) != despues.get(clave):
            print("  ", clave, antes.get(clave), "->", despues.get(clave))
    sys.exit(1)
print("SONDA-IGUAL")
'''


class Senuelos(unittest.TestCase):
    """La autocomprobación se hace sobre raíces señuelo del temporal: nunca se siembra nada en la casa real."""

    def setUp(self):
        self.carpeta = tempfile.mkdtemp(prefix="guarda-senuelos-", dir=_base_pruebas())
        self.addCleanup(shutil.rmtree, self.carpeta, True)
        self.hook = guarda.instalar_hook(self.carpeta)

    def senuelos(self) -> str:
        return os.path.realpath(os.path.join(self.carpeta, "senuelos"))

    def canarios(self) -> list[str]:
        return [n for _, _, nombres in os.walk(self.senuelos()) for n in nombres if "canario-guarda" in n]

    def solo_raiz(self, relativa: str = ".cache"):
        """Una sola raíz señuelo: la autocomprobación queda corta y determinista."""
        return mock.patch.object(guarda, "RAICES_RELATIVAS", (relativa,))

    def test_autocomprobacion_no_da_errores_con_el_hook_activo(self):
        # Ejecución real (hook y lsof reales) sobre el señuelo: la detección ve las escrituras de la suite
        # y no atribuye las ajenas; al terminar no queda ningún canario.
        with self.solo_raiz():
            errores, avisos = guarda.verificar_canarios(self.carpeta, self.hook)
        self.assertEqual(errores, [])
        self.assertEqual(avisos, [])
        self.assertEqual(self.canarios(), [])

    def test_el_hook_registra_la_escritura_del_senuel(self):
        # Capa 2a cableada sobre el señuelo: el registro contiene las rutas del canario (también la efímera,
        # que la fotografía no ve). Mutación: gancho sin audit hook, entorno sin GESTOR_GUARDA_REGISTRO o
        # prefijos que no cubran el señuelo → el registro queda vacío y la comprobación falla.
        with self.solo_raiz():
            guarda.verificar_canarios(self.carpeta, self.hook)
        registradas: set[str] = set()
        for reg in glob.glob(os.path.join(self.carpeta, "canario-*.reg")):
            registradas |= guarda.leer_registro(reg)
        esperadas = {
            os.path.realpath(os.path.join(self.senuelos(), ".cache", f".canario-guarda-{os.getpid()}-{x}"))
            for x in ("0a", "0e")
        }
        self.assertTrue(esperadas <= registradas, f"faltan {esperadas - registradas} en {registradas}")

    def test_deteccion_cae_si_el_hook_no_registra_sobre_el_senuel(self):
        # Con el gancho inerte y el muestreo ciego (para que la capa 2b no compense por azar una escritura
        # de milisegundos), nadie ve la escritura de la suite en el señuelo: la autocomprobación debe dar
        # errores (la suite fallaría igual que ahora). Mutación: que la autocomprobación deje de reportar
        # errores (`if ruta not in cl["suite"]:` → `if False:`) → los errores desaparecen y la prueba falla.
        ciego = mock.patch.object(guarda, "_EJECUTOR_LSOF",
                                  lambda argumentos, **opciones:
                                  subprocess.CompletedProcess(argumentos, 0, stdout="", stderr=""))
        inerte = mock.patch.object(guarda, "HOOK_FUENTE", "pass\n")
        with ciego, inerte, self.solo_raiz():
            carpeta = tempfile.mkdtemp(prefix="guarda-senuelos-inerte-", dir=_base_pruebas())
            self.addCleanup(shutil.rmtree, carpeta, True)
            hook = guarda.instalar_hook(carpeta)
            errores, _ = guarda.verificar_canarios(carpeta, hook)
        self.assertTrue(any("NO detectada" in error for error in errores), errores)

    def test_excepcion_a_mitad_no_deja_residuos_en_el_senuel(self):
        # Un fallo a mitad de la verificación no deja canarios en el señuelo (el finally de `_canario`).
        # Mutación: `_canario` sin finally → el canario queda y la prueba falla. Que la corrida no toque la
        # casa real lo cubre la sonda de «raíces observadas».
        def falso(argv, env, cwd, carpeta, nombre, prefijos=None):
            ruta = argv[-1]
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            with open(ruta, "w", encoding="utf-8") as f:
                f.write("canario")
            raise RuntimeError("simulada a mitad de la verificación")

        with mock.patch.object(guarda, "RAICES_RELATIVAS", (".cache",)), \
                mock.patch.object(guarda, "ejecutar_vigilado", falso):
            with self.assertRaises(RuntimeError):
                guarda.verificar_canarios(self.carpeta, self.hook)
        self.assertEqual(self.canarios(), [])

    def test_borrar_carpeta_guarda_quita_los_senuelos(self):
        # La carpeta de trabajo de la guardia (señuelos, registros) se retira entera al final de la corrida.
        with self.solo_raiz():
            guarda.verificar_canarios(self.carpeta, self.hook)
        self.assertTrue(os.path.isdir(self.senuelos()))
        guarda.borrar_carpeta_guarda(self.carpeta)
        self.assertFalse(os.path.exists(self.carpeta))

    def test_la_autocomprobacion_no_escribe_en_las_raices_observadas(self):
        # Corrida completa de la guarda (autocomprobación sobre las ocho raíces + ciclo de observación del
        # runner) con CASA falsa inyectada en un subproceso: la instantánea de solo lectura de nombres,
        # inodos y mtimes de las raíces observadas no cambia. Mutación: reintroducir una escritura en CASA
        # (p. ej. volver a sembrar canarios) → la instantánea cambia y la prueba falla.
        lib = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
        carpeta = tempfile.mkdtemp(prefix="guarda-sonda-", dir=_base_pruebas())
        self.addCleanup(shutil.rmtree, carpeta, True)
        casa = tempfile.mkdtemp(prefix="guarda-sonda-casa-", dir=_base_pruebas())
        self.addCleanup(shutil.rmtree, casa, True)
        env = dict(os.environ)
        env["HOME"] = casa
        r = subprocess.run([sys.executable, "-P", "-c", _SONDA_CASA_FALSA, lib, casa, carpeta],
                           capture_output=True, text=True, timeout=300, env=env)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("SONDA-IGUAL", r.stdout)


class ModoAisladoOptIn(unittest.TestCase):
    """Con GESTOR_GUARDA_CASA la guardia no llama a pwd.getpwuid ni inspecciona el HOME real."""

    def _lib(self) -> str:
        return os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))

    def test_modo_aislado_confina_casa_y_no_consulta_pwd_getpwuid(self):
        casa = tempfile.mkdtemp(prefix="guarda-casa-aislada-", dir=_base_pruebas())
        self.addCleanup(shutil.rmtree, casa, True)
        codigo = (
            "import importlib, os, pwd, sys\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "from gestor_modelos import guarda_pruebas as g\n"
            "def _prohibido(uid):\n"
            "    raise AssertionError('pwd.getpwuid no debe invocarse en modo aislado')\n"
            "pwd.getpwuid = _prohibido\n"
            "g = importlib.reload(g)\n"
            "esperada = os.path.realpath(sys.argv[2])\n"
            "assert g.MODO_AISLADO is True, g.MODO_AISLADO\n"
            "assert g.CASA == esperada, (g.CASA, esperada)\n"
            "pref = esperada + os.sep\n"
            "assert all(r.startswith(pref) for r in g.RAICES), g.RAICES\n"
            "assert all(p.startswith(pref) for p in g.PREFIJOS), g.PREFIJOS\n"
            "assert all(r.startswith(pref) for r in g.GUARDA_EXCLUIDAS), g.GUARDA_EXCLUIDAS\n"
            "assert all(p.startswith(pref) for p in g.GUARDA_PREFIJOS_SISTEMA), g.GUARDA_PREFIJOS_SISTEMA\n"
            "antes = g.fotografiar()\n"
            "d = os.path.join(esperada, '.cache')\n"
            "os.makedirs(d, exist_ok=True)\n"
            "marca = os.path.join(d, 'cambio.txt')\n"
            "open(marca, 'w', encoding='utf-8').write('ok')\n"
            "cambios = g.cambios_entre(antes, g.fotografiar())\n"
            "assert marca in cambios, cambios\n"
            "print('AISLADO-OK')\n"
        )
        env = {k: v for k, v in os.environ.items() if k != "GESTOR_GUARDA_REGISTRO"}
        env["GESTOR_GUARDA_CASA"] = casa
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        r = subprocess.run([sys.executable, "-B", "-P", "-c", codigo, self._lib(), casa],
                           capture_output=True, text=True, timeout=60, env=env)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("AISLADO-OK", r.stdout)

    def test_modo_aislado_rechaza_casa_vacia_o_relativa(self):
        for invalida in ("", "   ", "relativa/falsa"):
            codigo = (
                "import sys\n"
                "sys.path.insert(0, sys.argv[1])\n"
                "try:\n"
                "    from gestor_modelos import guarda_pruebas\n"
                "except RuntimeError as e:\n"
                "    print('RECHAZADA:', e)\n"
                "    sys.exit(0)\n"
                "sys.exit(1)\n"
            )
            env = dict(os.environ)
            env["GESTOR_GUARDA_CASA"] = invalida
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            r = subprocess.run([sys.executable, "-B", "-P", "-c", codigo, self._lib()],
                               capture_output=True, text=True, timeout=30, env=env)
            self.assertEqual(r.returncode, 0, f"valor={invalida!r}: {r.stdout}{r.stderr}")
            self.assertIn("RECHAZADA:", r.stdout)

    def test_modo_por_defecto_conserva_pwd_getpwuid(self):
        casa_defecto = tempfile.mkdtemp(prefix="guarda-casa-defecto-", dir=_base_pruebas())
        self.addCleanup(shutil.rmtree, casa_defecto, True)
        codigo = (
            "import importlib, os, pwd, sys, types\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "os.environ.pop('GESTOR_GUARDA_CASA', None)\n"
            "from gestor_modelos import guarda_pruebas as g\n"
            "llamadas = []\n"
            "def _falso(uid):\n"
            "    llamadas.append(uid)\n"
            "    return types.SimpleNamespace(pw_dir=sys.argv[2])\n"
            "pwd.getpwuid = _falso\n"
            "g = importlib.reload(g)\n"
            "assert g.MODO_AISLADO is False, g.MODO_AISLADO\n"
            "assert g.CASA == sys.argv[2], (g.CASA, sys.argv[2])\n"
            "assert len(llamadas) == 1, llamadas\n"
            "print('DEFECTO-OK')\n"
        )
        env = dict(os.environ)
        env.pop("GESTOR_GUARDA_CASA", None)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        r = subprocess.run([sys.executable, "-B", "-P", "-c", codigo, self._lib(), casa_defecto],
                           capture_output=True, text=True, timeout=30, env=env)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("DEFECTO-OK", r.stdout)
