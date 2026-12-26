"""Guarda de residuos: una ejecución focal no deja directorios nuevos.

Lanza la suite focal de los ocho archivos que corrigió la unidad en un `BRIDA_TMP` privado — la
comparación no la ensucia otra suite concurrente — y compara el espacio `pruebas-gestor` antes y
después: las entradas de primer nivel y las de `aislados` (donde cada proceso aislado deja su
scratch). Además sonda el scratch `aislados/<pid>` con un proceso aislado propio: escribe bajo
`HF_HUB` y sale; el `atexit` de `rutas` debe borrar su pid al salir. Si alguien quita una limpieza
(`addCleanup`, el `atexit` de `rutas`) o un proceso hijo sigue escribiendo, la guarda falla y lista
el residuo.

Sin `BRIDA_TMP` exportado no se omite: reserva su propio directorio bajo `tmp/` del repo y lo
retira al terminar, para que la guarda compruebe algo también con `python -m unittest` directo.
"""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos import borrado_temporales  # noqa: E402

# La propia guarda no se lanza a sí misma (recursión): la ejecuta la suite como cualquier otro
# archivo. Cua driver y paquete_sin_pyc ejercitan también uv-origen y cwd-seguro.
ARCHIVOS_FOCALES = (
    "test_app_ejecutar",
    "test_app_despacho",
    "test_motores_modalidades",
    "test_actualizaciones",
    "test_actualizar",
    "test_actualizaciones_ausente",
    "test_seguridad_cli",
    "test_borrado_temporales",
    "test_cua_driver",
    "test_paquete_sin_pyc",
)

# Sonda aislada: escribe bajo HF_HUB (que vive en aislados/<pid>) y sale. El atexit de rutas borra
# su pid; si la guarda falla con residuo, delata la limpieza quitada.
_SONDA_AISLADA = """
import os, sys
sys.path.insert(0, sys.argv[1])
from gestor_modelos import rutas
os.makedirs(rutas.HF_HUB, exist_ok=True)
with open(os.path.join(rutas.HF_HUB, "sonda"), "w", encoding="utf-8") as f:
    f.write("sonda de la guarda\\n")
"""

# Sondas deterministas de dos procesos: comparten BRIDA_TMP y se coordinan por archivos de evento
# para que el primer proceso (creador) salga mientras el segundo sigue vivo.
_SONDA_CASA_CONCURRENTE = """
import os, shutil, sys
lib, borrar_hija = sys.argv[1], sys.argv[2] == "1"
if not sys.stdin.readline():
    sys.exit("sin señal de arranque")
sys.path.insert(0, lib)
from gestor_modelos import suite_pruebas as sp
casa = sp.preparar_casa_aislada()
with open(os.path.join(casa, "hija.txt"), "w", encoding="utf-8") as f:
    f.write("hija")
sys.stdout.write("@@listo@@" + casa + "\\n")
sys.stdout.flush()
if not sys.stdin.readline():
    sys.exit("sin señal de cierre")
if borrar_hija:
    shutil.rmtree(casa, ignore_errors=True)
"""

_SONDA_GUARDA_CONCURRENTE = """
import os, sys
lib, modo = sys.argv[1], sys.argv[2]
if not sys.stdin.readline():
    sys.exit("sin señal de arranque")
sys.path.insert(0, lib)
from gestor_modelos import suite_pruebas as sp


def _esperar_cierre(carpeta_guarda):
    with open(os.path.join(carpeta_guarda, "hija.txt"), "w", encoding="utf-8") as f:
        f.write("hija")
    sys.stdout.write("@@listo@@" + carpeta_guarda + "\\n")
    sys.stdout.flush()
    if not sys.stdin.readline():
        sys.exit("sin señal de cierre")


if modo == "directo":
    _base, carpeta_guarda = sp.preparar_carpeta_guarda()
    _esperar_cierre(carpeta_guarda)
else:
    def _correr_falso(args, archivos, carpeta_guarda):
        _esperar_cierre(carpeta_guarda)
        return 0

    sp._correr = _correr_falso
    sys.argv = ["suite_pruebas.py", "--archivos", "borrado_temporales"]
    sys.exit(sp.main())
"""


def _raiz_reserva() -> str:
    """Reserva propia cuando no hay BRIDA_TMP: `tmp/` del repo, creado si falta."""
    raiz = os.path.join(str(Path(__file__).resolve().parents[3]), "tmp")
    os.makedirs(raiz, exist_ok=True)
    return raiz


def _residuos(raiz: str) -> set[str]:
    """Entradas de primer nivel de `raiz`, más las de `aislados` (scratch por proceso aislado)."""
    entradas = set(os.listdir(raiz)) if os.path.isdir(raiz) else set()
    aislados = os.path.join(raiz, "aislados")
    if os.path.isdir(aislados):
        entradas |= {f"aislados/{n}" for n in os.listdir(aislados)}
    return entradas


class TestGuardaResiduos(unittest.TestCase):
    def test_ejecucion_focal_no_deja_directorios_nuevos(self):
        brida_tmp = os.environ.get("BRIDA_TMP")
        reserva = None
        if brida_tmp is None:
            reserva = _raiz_reserva()
            brida_tmp = reserva
        self.addCleanup(self._retirar_reserva, reserva)
        privado = tempfile.mkdtemp(prefix="guarda-residuos-", dir=brida_tmp)
        self.addCleanup(borrado_temporales.borrar_arbol, privado)
        raiz = os.path.join(privado, "pruebas-gestor")
        os.makedirs(raiz)
        # El sandbox de la sonda debe estar dentro de su espacio reservado (lo valida rutas.py);
        # se crea antes de la fotografía, así que no cuenta como residuo.
        sandbox_sonda = os.path.join(raiz, "sandbox-sonda")
        os.makedirs(sandbox_sonda)
        home = os.path.join(privado, "home")
        os.makedirs(home)
        casa_guarda = os.path.join(privado, "casa-guarda")
        os.makedirs(casa_guarda)
        antes = _residuos(raiz)
        antes_raiz = _residuos(privado)
        # La suite anidada instala su propia guarda; no hereda el registro del proceso padre,
        # que atribuiría sus canarios intencionales al archivo externo.
        env = {k: v for k, v in os.environ.items()
               if k not in ("GESTOR_GUARDA_REGISTRO", "GESTOR_GUARDA_PREFIJOS")}
        env.update({
            "BRIDA_TMP": privado,
            "GESTOR_GUARDA_CASA": casa_guarda,
            "PYTHONDONTWRITEBYTECODE": "1",
        })
        r = subprocess.run(
            [sys.executable, "gestor_modelos/suite_pruebas.py",
             "--archivos", ",".join(a.removeprefix("test_") for a in ARCHIVOS_FOCALES)],
            cwd=LIB, capture_output=True, text=True, timeout=1800, env=env,
        )
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])
        r_sonda = subprocess.run(
            [sys.executable, "-c", _SONDA_AISLADA, LIB],
            cwd=LIB, capture_output=True, text=True, timeout=120,
            env={**env, "GESTOR_PRUEBA": sandbox_sonda, "GESTOR_PRUEBA_RAIZ": entorno.volumen_de_sandbox(sandbox_sonda),
                 "HOME": home},
        )
        self.assertEqual(r_sonda.returncode, 0, r_sonda.stdout[-1000:] + r_sonda.stderr[-2000:])
        despues = _residuos(raiz)
        despues_raiz = _residuos(privado)
        self.assertEqual(despues - antes, set(),
                         "la ejecución focal dejó directorios nuevos en pruebas-gestor: "
                         f"{sorted(despues - antes)}")
        self.assertEqual(despues_raiz - antes_raiz, set(),
                         "la ejecución focal dejó directorios nuevos en BRIDA_TMP: "
                         f"{sorted(despues_raiz - antes_raiz)}")
        aislados = os.path.join(raiz, "aislados")
        if os.path.isdir(aislados):
            self.assertEqual(os.listdir(aislados), [],
                             "aislados no queda vacío (¿atexit de rutas quitado?): "
                             f"{os.listdir(aislados)}")

    def test_conserva_carpetas_preexistentes_en_brida_tmp(self):
        brida_tmp = os.environ.get("BRIDA_TMP")
        reserva = None
        if brida_tmp is None:
            reserva = _raiz_reserva()
            brida_tmp = reserva
        self.addCleanup(self._retirar_reserva, reserva)
        privado = tempfile.mkdtemp(prefix="guarda-preexistentes-", dir=brida_tmp)
        self.addCleanup(borrado_temporales.borrar_arbol, privado)
        preexistentes = (
            os.path.join(privado, "casas-prueba"),
            os.path.join(privado, "guarda-prueba"),
            os.path.join(privado, "cwd-seguro"),
            os.path.join(privado, "pruebas-gestor", "uv-origen"),
        )
        for ruta in preexistentes:
            modo = 0o700 if os.path.basename(ruta) == "cwd-seguro" else 0o755
            os.makedirs(ruta, mode=modo)
        casa_guarda = os.path.join(privado, "casa-guarda")
        os.makedirs(casa_guarda)
        env = {k: v for k, v in os.environ.items()
               if k not in ("GESTOR_GUARDA_REGISTRO", "GESTOR_GUARDA_PREFIJOS")}
        env.update({
            "BRIDA_TMP": privado,
            "GESTOR_GUARDA_CASA": casa_guarda,
            "PYTHONDONTWRITEBYTECODE": "1",
        })
        r = subprocess.run(
            [sys.executable, "gestor_modelos/suite_pruebas.py",
             "--archivos", "cua_driver,paquete_sin_pyc"],
            cwd=LIB, capture_output=True, text=True, timeout=300, env=env,
        )
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])
        for ruta in preexistentes:
            self.assertTrue(os.path.isdir(ruta), f"borró una carpeta preexistente: {ruta}")

    def _preparar_escenario_concurrente(self, prefijo: str):
        brida_tmp = os.environ.get("BRIDA_TMP")
        reserva = None
        if brida_tmp is None:
            reserva = _raiz_reserva()
            brida_tmp = reserva
        self.addCleanup(self._retirar_reserva, reserva)
        control = tempfile.mkdtemp(prefix=prefijo, dir=brida_tmp)
        self.addCleanup(borrado_temporales.borrar_arbol, control)
        compartido = os.path.join(control, "brida-tmp")
        home = os.path.join(control, "home")
        tmp = os.path.join(control, "tmp")
        locks = os.path.join(control, "locks")
        casa_guarda = os.path.join(control, "casa-guarda")
        for carpeta in (compartido, home, tmp, locks, casa_guarda):
            os.makedirs(carpeta, mode=0o700)
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": home,
            "TMPDIR": tmp,
            "BRIDA_TMP": compartido,
            "BRIDA_PUERTO_LOCK_DIR": locks,
            "GESTOR_GUARDA_CASA": casa_guarda,
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        return control, compartido, env

    def _esperar_listo(self, proc: subprocess.Popen) -> str:
        """Lee la ruta que anuncia el proceso por stdout: despierta al hecho, o al cerrarse la tubería.

        Ignora lo que el proceso escriba antes del aviso, como la cabecera de la suite anidada.
        """
        previas = []
        while True:
            linea = proc.stdout.readline()
            if not linea:
                salida = "".join(previas) + (proc.stderr.read() or "") + (proc.stdout.read() or "")
                self.fail(f"el proceso {proc.pid} salió antes de tiempo (rc={proc.poll()}): {salida}")
            if linea.startswith("@@listo@@"):
                return linea[len("@@listo@@"):].strip()
            previas.append(linea)

    @staticmethod
    def _senal(proc: subprocess.Popen, texto: str) -> None:
        proc.stdin.write(texto + "\n")
        proc.stdin.flush()

    @staticmethod
    def _cerrar_proceso(proc: subprocess.Popen) -> None:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=10)
        for flujo in (proc.stdin, proc.stdout, proc.stderr):
            if flujo is not None:
                flujo.close()

    def _ejecutar_par_concurrente(
        self,
        control: str,
        compartido: str,
        env: dict[str, str],
        codigo: str,
        arg_extra: str,
        prefijo_raiz: str,
        preexistente_fija: bool,
        preexistente_por_pid: bool,
    ) -> tuple[str, str, list[tuple[str, str]]]:
        semillas: list[tuple[str, str]] = []
        if preexistente_fija:
            base_fija = os.path.join(compartido, prefijo_raiz)
            os.makedirs(base_fija, mode=0o755)
            marca_fija = os.path.join(base_fija, "centinela.txt")
            with open(marca_fija, "w", encoding="utf-8") as f:
                f.write("conservar-fija")
            semillas.append((base_fija, marca_fija))

        procesos: list[subprocess.Popen] = []
        for _ in (1, 2):
            proc = subprocess.Popen(
                [sys.executable, "-B", "-P", "-c", codigo, LIB, arg_extra],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                text=True, env=env,
            )
            self.addCleanup(self._cerrar_proceso, proc)
            procesos.append(proc)

        p1, p2 = procesos
        if preexistente_por_pid:
            for proc in (p1, p2):
                base_pid = os.path.join(compartido, f"{prefijo_raiz}-{proc.pid}")
                os.makedirs(base_pid, mode=0o755)
                marca_pid = os.path.join(base_pid, "centinela.txt")
                with open(marca_pid, "w", encoding="utf-8") as f:
                    f.write(f"conservar-{proc.pid}")
                semillas.append((base_pid, marca_pid))

        self._senal(p1, "vamos")
        hija1 = self._esperar_listo(p1)
        self._senal(p2, "vamos")
        hija2 = self._esperar_listo(p2)

        raiz1 = os.path.dirname(hija1)
        raiz2 = os.path.dirname(hija2)
        self.assertNotEqual(hija1, hija2)
        self.assertNotEqual(raiz1, raiz2, f"ambos procesos compartieron la misma raíz: {raiz1}")
        self.assertTrue(os.path.basename(raiz1).startswith(f"{prefijo_raiz}-{p1.pid}-"), raiz1)
        self.assertTrue(os.path.basename(raiz2).startswith(f"{prefijo_raiz}-{p2.pid}-"), raiz2)

        # El creador termina mientras el segundo runner sigue vivo.
        self._senal(p1, "cerrar")
        p1.wait()
        self.assertEqual(p1.returncode, 0, (p1.stdout.read() or "") + (p1.stderr.read() or ""))
        self.assertFalse(os.path.exists(hija1), f"no borró la hija del creador: {hija1}")
        self.assertFalse(os.path.exists(raiz1), f"no borró la raíz del creador: {raiz1}")
        self.assertTrue(os.path.isfile(os.path.join(hija2, "hija.txt")),
                        "terminar el creador afectó al segundo runner")

        # Termina el segundo runner.
        self._senal(p2, "cerrar")
        p2.wait()
        self.assertEqual(p2.returncode, 0, (p2.stdout.read() or "") + (p2.stderr.read() or ""))
        self.assertFalse(os.path.exists(hija2), f"no borró la hija del segundo runner: {hija2}")
        self.assertFalse(os.path.exists(raiz2), f"no borró la raíz del segundo runner: {raiz2}")
        return raiz1, raiz2, semillas

    def test_dos_procesos_casas_prueba_sin_residuos_y_conserva_preexistente(self):
        # Caso 1: BRIDA_TMP vacío y borrado explícito de la hija (carrera exacta de dos runners).
        control, compartido, env = self._preparar_escenario_concurrente("casas-concurrente-vacio-")
        self._ejecutar_par_concurrente(
            control, compartido, env, _SONDA_CASA_CONCURRENTE, "1", "casas-prueba", False, False,
        )
        self.assertEqual(os.listdir(compartido), [])

        # Caso 2: sin borrado manual de la hija y con raíces preexistentes (fija y por PID).
        control2, compartido2, env2 = self._preparar_escenario_concurrente("casas-preexistente-")
        _r1, _r2, semillas2 = self._ejecutar_par_concurrente(
            control2, compartido2, env2, _SONDA_CASA_CONCURRENTE, "0", "casas-prueba", True, True,
        )
        esperadas2 = {os.path.basename(ruta) for ruta, _ in semillas2}
        self.assertEqual(set(os.listdir(compartido2)), esperadas2)
        for ruta, marca in semillas2:
            self.assertTrue(os.path.isdir(ruta), f"borró raíz preexistente: {ruta}")
            self.assertTrue(os.path.isfile(marca), f"borró contenido preexistente: {marca}")

    def test_dos_procesos_guarda_prueba_sin_residuos_y_conserva_preexistente(self):
        # Caso 1: dos ejecuciones concurrentes reales de suite_pruebas.main() en BRIDA_TMP vacío.
        control, compartido, env = self._preparar_escenario_concurrente("guarda-concurrente-main-")
        self._ejecutar_par_concurrente(
            control, compartido, env, _SONDA_GUARDA_CONCURRENTE, "main", "guarda-prueba", False, False,
        )
        self.assertEqual(os.listdir(compartido), [])

        # Caso 2: invocación directa de preparar_carpeta_guarda() con raíces preexistentes (fija y por PID).
        control2, compartido2, env2 = self._preparar_escenario_concurrente("guarda-preexistente-")
        _r1, _r2, semillas2 = self._ejecutar_par_concurrente(
            control2, compartido2, env2, _SONDA_GUARDA_CONCURRENTE, "directo", "guarda-prueba", True, True,
        )
        esperadas2 = {os.path.basename(ruta) for ruta, _ in semillas2}
        self.assertEqual(set(os.listdir(compartido2)), esperadas2)
        for ruta, marca in semillas2:
            self.assertTrue(os.path.isdir(ruta), f"borró raíz preexistente: {ruta}")
            self.assertTrue(os.path.isfile(marca), f"borró contenido preexistente: {marca}")

    @staticmethod
    def _retirar_reserva(raiz: str | None):
        """Retira la reserva propia solo si quedó vacía (nunca un tmp/ ajeno con contenido)."""
        if raiz is None:
            return
        try:
            os.rmdir(raiz)
        except OSError:
            pass
