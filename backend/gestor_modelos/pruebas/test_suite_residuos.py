"""La suite de pruebas no deja residuos ni borra sandboxes concurrentes."""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

LIB = Path(os.environ.get("GESTOR_LIB") or Path(__file__).resolve().parents[2]).resolve()
MODULO_FIXTURE = "suite_residuos_fixture"
CODIGO_FIXTURE = '''\
import os
import tempfile
import time
import unittest
from pathlib import Path

def esperar(ruta):
    limite = time.monotonic() + 20
    while not ruta.exists():
        if time.monotonic() >= limite:
            raise AssertionError(f"no llegó la señal esperada: {ruta.name}")
        time.sleep(0.02)

class TestEjecucionPublica(unittest.TestCase):
    def test_sandbox_conservado(self):
        # Restos que la prueba no limpia: fuera de su carpeta de aislamiento y con un archivo inmutable.
        from gestor_modelos import rutas
        resto = Path(tempfile.mkdtemp(prefix="olvidado-", dir=rutas.NVME_PRUEBAS)) / "inmutable"
        resto.touch()
        os.chflags(resto, 2)
        papel = os.environ.get("BRIDA_RESIDUOS_PAPEL")
        if papel is None:
            return
        barrera = Path(os.environ["BRIDA_RESIDUOS_BARRERA"])
        pid_suite = os.getppid()
        (barrera / f"{papel}.listo").write_text(str(pid_suite), encoding="utf-8")
        if papel == "primera":
            esperar(barrera / "liberar-primera")
            return
        esperar(barrera / "primera-terminada")
        raiz = Path(os.environ["BRIDA_RESIDUOS_RAIZ"])
        self.assertTrue(raiz.is_dir(), "la primera ejecución eliminó la raíz compartida")
        self.assertTrue(Path(os.environ["HOME"]).is_dir(), "se perdió la casa de la segunda ejecución")
        self.assertTrue(list(raiz.glob(f"guarda-prueba-{pid_suite}-*")), "se perdió la guarda de la segunda ejecución")
'''
CODIGO_GANCHO_CARRERA = '''\
import os

_objetivo = os.environ.get("BRIDA_RESIDUOS_RETIRAR_TRAS_MKDIR")
_marca = os.environ.get("BRIDA_RESIDUOS_MARCA")
_makedirs_original = os.makedirs
_retirado = False

def _makedirs_con_retiro(path, *args, **kwargs):
    global _retirado
    resultado = _makedirs_original(path, *args, **kwargs)
    if _objetivo and not _retirado and os.path.abspath(os.fspath(path)) == os.path.abspath(_objetivo):
        _retirado = True
        os.rmdir(_objetivo)
        if _marca:
            with open(_marca, "w", encoding="utf-8") as archivo:
                archivo.write("rmdir intercalado")
    return resultado

if _objetivo:
    os.makedirs = _makedirs_con_retiro
'''


def _arbol(raiz: Path) -> tuple[str, ...]:
    return tuple(sorted(p.relative_to(raiz).as_posix() for p in raiz.rglob("*")))


def _esperar(condicion, procesos: tuple[subprocess.Popen, ...], plazo: float) -> bool:
    limite = time.monotonic() + plazo
    while time.monotonic() < limite:
        if condicion():
            return True
        if any(proceso.poll() is not None for proceso in procesos):
            return False
        time.sleep(0.02)
    return condicion()


class TestResiduosSuite(unittest.TestCase):
    def setUp(self):
        base = os.environ.get("GESTOR_PRUEBA")
        self.assertTrue(base and os.path.isdir(base), "la prueba requiere el sandbox de la suite")
        self.scratch = Path(tempfile.mkdtemp(prefix="suite-residuos-", dir=base))
        self.addCleanup(shutil.rmtree, self.scratch, True)
        checkout = self.scratch / "checkout"
        destino = checkout / "backend" / "gestor_modelos"
        shutil.copytree(LIB / "gestor_modelos", destino,
                        ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        (destino / "pruebas" / f"test_{MODULO_FIXTURE}.py").write_text(
            CODIGO_FIXTURE, encoding="utf-8")
        self.checkout = checkout
        self.lib_copiada = checkout / "backend"
        self.script_copiado = destino / "suite_pruebas.py"
        self.datos = self.scratch / "datos"
        self.datos.mkdir()
        self.candados = self.scratch / "candados"
        self.candados.mkdir(mode=0o700)
        self.binarios = self.scratch / "binarios"
        self.binarios.mkdir()
        self.casa_guarda = self.scratch / "casa-guarda"
        self.casa_guarda.mkdir()
        self.gancho_carrera = self.scratch / "gancho-carrera"
        self.gancho_carrera.mkdir()
        (self.gancho_carrera / "sitecustomize.py").write_text(
            CODIGO_GANCHO_CARRERA, encoding="utf-8")

    def _entorno(
        self, nombre: str, brida_tmp: Path | None = None, *, simular_carrera: bool = False,
    ) -> dict[str, str]:
        casa = self.scratch / f"casa-{nombre}"
        temporal = self.scratch / f"temporal-{nombre}"
        casa.mkdir()
        temporal.mkdir()
        entorno = {
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(casa),
            "CFFIXED_USER_HOME": str(casa),
            "TMPDIR": str(temporal),
            "BRIDA_DATA_ROOT": str(self.datos),
            "BRIDA_PUERTO_LOCK_DIR": str(self.candados),
            "GESTOR_BIN": str(self.binarios),
            "GESTOR_GUARDA_CASA": str(self.casa_guarda),
            "PYTHONNOUSERSITE": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        if brida_tmp is not None:
            entorno["BRIDA_TMP"] = str(brida_tmp)
        if simular_carrera:
            self.assertIsNotNone(brida_tmp)
            entorno["PYTHONPATH"] = str(self.gancho_carrera)
            entorno["BRIDA_RESIDUOS_RETIRAR_TRAS_MKDIR"] = str(brida_tmp / "pruebas-gestor")
            entorno["BRIDA_RESIDUOS_MARCA"] = str(self.scratch / f"{nombre}-rmdir-intercalado")
        return entorno

    def _ejecutar(
        self, nombre: str, brida_tmp: Path | None = None, *, simular_carrera: bool = False,
    ) -> str:
        entorno = self._entorno(nombre, brida_tmp, simular_carrera=simular_carrera)
        registro = self.scratch / f"{nombre}.log"
        resultado = subprocess.run(
            [sys.executable, "-B", str(self.script_copiado), "--archivos", MODULO_FIXTURE],
            cwd=self.lib_copiada, env=entorno, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, timeout=60,
        )
        salida = resultado.stdout
        self.assertEqual(resultado.returncode, 0, f"rc={resultado.returncode}\n{salida[-4000:]}")
        self.assertIn("Fallos: 0", salida)
        registro.write_text(salida, encoding="utf-8")
        return salida

    def test_un_nombre_que_no_existe_no_pasa_por_verde(self) -> None:
        resultado = subprocess.run(
            [sys.executable, "-B", str(self.script_copiado), "--archivos", f"{MODULO_FIXTURE},inexistente"],
            cwd=self.lib_copiada, env=self._entorno("inexistente", self.scratch), capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(resultado.returncode, 2)
        self.assertIn("inexistente", resultado.stderr)
        self.assertNotIn(MODULO_FIXTURE, resultado.stderr)

    def _comprobar_raiz_explicita(
        self, nombre: str, padres: tuple[str, ...], *, contenido_ajeno: bool = True,
    ) -> None:
        raiz = self.scratch / f"raiz-{nombre}"
        raiz.mkdir()
        if contenido_ajeno:
            (raiz / "contenido-ajeno").write_text("se conserva", encoding="utf-8")
        for padre in padres:
            (raiz / padre).mkdir()
        antes = _arbol(raiz)
        salida = self._ejecutar(f"explicita-{nombre}", raiz)
        self.assertIn("Tests: 1 (1 ejecutados, 0 omitidos)", salida)
        self.assertTrue(raiz.is_dir(), "la suite eliminó la raíz explícita")
        self.assertNotIn(
            f"AVISO: se conserva el directorio temporal {raiz}:", salida,
            "la suite intentó retirar la raíz explícita",
        )
        despues = _arbol(raiz)
        self.assertEqual(despues, antes,
                         f"BRIDA_TMP cambió: antes={antes}, después={despues}")

    def test_raiz_explicita_no_deja_padres_propios(self):
        self._comprobar_raiz_explicita("nueva", (), contenido_ajeno=False)

    def test_raiz_explicita_preserva_padres_existentes(self):
        self._comprobar_raiz_explicita(
            "existente", ("pruebas-gestor", "casas-prueba", "guarda-prueba"))
        raiz = self.checkout / "tmp"
        self.assertFalse(raiz.exists(), "la raíz predeterminada de la copia debe empezar ausente")
        salida = self._ejecutar("predeterminada-ausente")
        self.assertFalse(raiz.exists(), "la suite dejó residuos bajo la raíz predeterminada")
        self.assertNotIn(
            f"AVISO: se conserva el directorio temporal {raiz}:", salida,
            "la suite avisó por contenido creado por su propia ejecución",
        )

        (raiz / "casas-prueba").mkdir(parents=True)
        (raiz / "guarda-prueba").mkdir()
        antes = _arbol(raiz)
        salida = self._ejecutar("predeterminada-existente")
        self.assertTrue(raiz.is_dir(), "la suite eliminó la raíz predeterminada preexistente")
        self.assertNotIn(
            f"AVISO: se conserva el directorio temporal {raiz}:", salida,
            "la suite intentó retirar la raíz predeterminada preexistente",
        )
        self.assertEqual(_arbol(raiz), antes,
                         f"BRIDA_TMP predeterminada cambió: antes={antes}, después={_arbol(raiz)}")

    def test_sandbox_concurrente_no_se_borra(self):
        raiz_carrera = self.scratch / "raiz-carrera-rmdir"
        raiz_carrera.mkdir()
        salida_carrera = self._ejecutar(
            "carrera-rmdir", raiz_carrera, simular_carrera=True)
        marca_carrera = self.scratch / "carrera-rmdir-rmdir-intercalado"
        self.assertTrue(marca_carrera.is_file(), "la sonda no retiró el padre entre mkdir y mkdtemp")
        self.assertIn("Fallos: 0", salida_carrera)
        self.assertTrue(raiz_carrera.is_dir(), "la suite eliminó la raíz explícita durante la carrera")
        self.assertEqual(_arbol(raiz_carrera), (), "la sonda dejó residuos en la raíz explícita")

        barrera = self.scratch / "barrera"
        barrera.mkdir()
        raiz = self.checkout / "tmp"
        self.assertFalse(raiz.exists(), "la raíz predeterminada de la copia debe empezar ausente")
        procesos: dict[str, subprocess.Popen] = {}
        registros: dict[str, Path] = {}
        for papel in ("primera", "segunda"):
            entorno = self._entorno(papel)
            entorno["BRIDA_RESIDUOS_BARRERA"] = str(barrera)
            entorno["BRIDA_RESIDUOS_PAPEL"] = papel
            entorno["BRIDA_RESIDUOS_RAIZ"] = str(raiz)
            registro = self.scratch / f"{papel}.log"
            with registro.open("w", encoding="utf-8") as salida:
                procesos[papel] = subprocess.Popen(
                    [sys.executable, "-B", str(self.script_copiado), "--archivos", MODULO_FIXTURE],
                    cwd=self.lib_copiada, env=entorno, stdout=salida,
                    stderr=subprocess.STDOUT,
                )
            registros[papel] = registro
            # La segunda arranca cuando la primera ya vio que la raíz no existía y la creó: solo entonces le toca
            # retirarla, y avisar si no puede.
            _esperar(raiz.is_dir, tuple(procesos.values()), 30)

        try:
            listos = lambda: all((barrera / f"{papel}.listo").is_file()
                                 for papel in ("primera", "segunda"))
            self.assertTrue(_esperar(listos, tuple(procesos.values()), 30),
                            "las dos ejecuciones no llegaron juntas a la prueba pública")
            (barrera / "liberar-primera").touch()
            rc_primera = procesos["primera"].wait(timeout=45)
            self.assertTrue(raiz.is_dir(),
                            "la primera ejecución eliminó la raíz compartida")
            (barrera / "primera-terminada").touch()
            rc_segunda = procesos["segunda"].wait(timeout=45)
            for papel, codigo in (("primera", rc_primera), ("segunda", rc_segunda)):
                salida = registros[papel].read_text(encoding="utf-8", errors="replace")
                self.assertEqual(codigo, 0, f"{papel}: rc={codigo}\n{salida[-4000:]}")
                self.assertIn("Fallos: 0", salida)
                if papel == "primera":
                    aviso_raiz = f"AVISO: se conserva el directorio temporal {raiz}:"
                    self.assertIn(aviso_raiz, salida,
                                  "la raíz compartida no debe borrarse ni fallar en silencio")
        finally:
            (barrera / "liberar-primera").touch()
            (barrera / "primera-terminada").touch()
            for proceso in procesos.values():
                try:
                    proceso.wait(timeout=25)
                except subprocess.TimeoutExpired:
                    proceso.terminate()
                    proceso.wait(timeout=5)

