"""El paquete es autosuficiente: `motores_prueba` viaja dentro y una copia en otro HOME lo importa.

Regresión de u11: la batería sobre una copia del paquete daba 11 fallos y 12 errores porque el
probador de motores era un hermano del paquete en `~/.local/lib` y las pruebas y los hijos lo
importaban por su nombre de nivel superior. También fija que las lecturas de la instalación (los
CLI) caigan al HOME canónico cuando el HOME está aislado.
"""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno   # noqa: E402


class TestProbadorEmpaquetado(unittest.TestCase):
    def test_el_modulo_de_nivel_superior_es_el_del_paquete(self):
        import motores_prueba
        from gestor_modelos import motores_prueba as empaquetado

        self.assertIs(motores_prueba, empaquetado)
        self.assertTrue(callable(motores_prueba.probar_spec))

    def test_una_copia_sin_hermanos_importa_el_probador(self):
        """El hijo arranca como el trabajador real: primero el paquete, después el nombre suelto."""
        import gestor_modelos

        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            os.symlink(os.path.dirname(os.path.abspath(gestor_modelos.__file__)),
                       os.path.join(d, "gestor_modelos"), target_is_directory=True)
            r = subprocess.run(
                [sys.executable, "-c",
                 "import gestor_modelos, motores_prueba; print(motores_prueba.__name__)"],
                cwd=d,
                env={"PYTHONPATH": d, "PATH": "/usr/bin:/bin", "HOME": d,
                     "PYTHONDONTWRITEBYTECODE": "1"},
                capture_output=True, text=True, timeout=60,
            )
        self.assertEqual(r.returncode, 0, r.stderr[-1500:])
        self.assertEqual(r.stdout.strip(), "gestor_modelos.motores_prueba")


class TestLecturasDeLaInstalacion(unittest.TestCase):
    def test_ruta_prefiere_el_home_en_uso(self):
        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            os.makedirs(os.path.join(d, ".local", "bin"))
            propia = os.path.join(d, ".local", "bin", "herramienta-de-prueba")
            open(propia, "w").close()
            with mock.patch.object(entorno, "H", d):
                self.assertEqual(entorno.ruta(".local/bin/herramienta-de-prueba"), propia)

    def test_ruta_cae_a_la_canonica(self):
        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            canonica = os.path.join(d, "canonica")
            os.makedirs(os.path.join(canonica, ".local", "bin"))
            open(os.path.join(canonica, ".local", "bin", "modelos-control"), "w").close()
            with mock.patch.object(entorno, "H", os.path.join(d, "otra")), mock.patch.object(entorno, "H_CANONICO", canonica):
                ruta = entorno.ruta(".local/bin/modelos-control")
        self.assertEqual(ruta, os.path.join(canonica, ".local", "bin", "modelos-control"))

    def test_ruta_avisa_si_no_esta_en_ninguna(self):
        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            with mock.patch.object(entorno, "H", d):
                with self.assertRaises(FileNotFoundError):
                    entorno.ruta(".local/bin/no-existe-en-ninguna-instalacion")

    def test_orden_propia_viaja_con_el_paquete_aunque_haya_otra_en_el_home(self):
        from gestor_modelos import rutas

        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            os.makedirs(os.path.join(d, ".local", "bin"))
            open(os.path.join(d, ".local", "bin", "mcode-catalogo"), "w").close()
            with mock.patch.object(rutas, "H", d), mock.patch.dict(os.environ):
                os.environ.pop("GESTOR_BIN", None)
                backend = os.path.dirname(os.path.dirname(os.path.realpath(rutas.__file__)))
                self.assertEqual(rutas.orden_propia("mcode-catalogo"), os.path.join(backend, "bin", "mcode-catalogo"))

    def test_gestor_bin_manda_sobre_la_orden_del_paquete(self):
        from gestor_modelos import rutas

        with mock.patch.dict(os.environ, {"GESTOR_BIN": "/carpeta con espacios"}):
            self.assertEqual(rutas.orden_propia("mcode-catalogo"), "/carpeta con espacios/mcode-catalogo")


class TestSecurityFalso(unittest.TestCase):
    """El doble de `security` registra, simula y rechaza lo que una prueba no puede tocar."""

    NOMBRE = "brida-prueba-0123456789abcdef.keychain-db"

    def _carpeta(self):
        return tempfile.TemporaryDirectory(
            prefix="security-falso-", dir=os.environ["GESTOR_PRUEBA"])

    def _doble(self, carpeta, nombre=None):
        return entorno.SecurityFalso(os.path.join(carpeta, nombre or self.NOMBRE))

    @staticmethod
    def _llamar(doble, *args, entrada=None):
        return doble([*entorno.PREFIJO_SECURITY, *args], input=entrada,
                     capture_output=True, text=True, timeout=4)

    def test_rechaza_el_nombre_del_llavero_de_inicio(self):
        with self._carpeta() as d:
            with self.assertRaisesRegex(AssertionError, "nombre de llavero de prueba"):
                self._doble(d, "login.keychain-db")

    def test_rechaza_un_enlace_al_llavero_real_aunque_el_home_este_aislado(self):
        with self._carpeta() as d, mock.patch.dict(os.environ, {"HOME": d}):
            real = entorno.llaveros_reales()[0]
            enlace = os.path.join(d, self.NOMBRE)
            os.symlink(real, enlace)
            with self.assertRaisesRegex(AssertionError, "llavero real"):
                self._doble(d)

    def test_rechaza_consultar_o_modificar_la_lista_de_busqueda(self):
        with self._carpeta() as d:
            doble = self._doble(d)
            with self.assertRaisesRegex(AssertionError, "lista de búsqueda"):
                self._llamar(doble, "list-keychains", "-d", "user")
            with self.assertRaisesRegex(AssertionError, "lista de búsqueda"):
                self._llamar(doble, "list-keychains", "-d", "user", "-s", doble.llavero)

    def test_exige_timeout_ruta_absoluta_y_salida_de_texto(self):
        with self._carpeta() as d:
            doble = self._doble(d)
            with self.assertRaisesRegex(AssertionError, "timeout"):
                doble(["security", "find-generic-password", "-a", "token", "-s", "x", doble.llavero],
                      input=None, capture_output=True, text=True, timeout=4)
            with self.assertRaisesRegex(AssertionError, "capturar la salida"):
                doble([*entorno.PREFIJO_SECURITY, "find-generic-password", "-a", "token",
                       "-s", "x", doble.llavero], input=None, timeout=4)

    def test_rechaza_un_llavero_ajeno_al_temporal(self):
        with self._carpeta() as d:
            doble = self._doble(d)
            ajeno = os.path.join(d, "brida-prueba-otra.keychain-db")
            with self.assertRaisesRegex(AssertionError, "llavero real|llavero temporal"):
                self._llamar(doble, "find-generic-password", "-a", "token", "-s", "x", ajeno)

    def test_simula_alta_lectura_borrado_y_duplicado(self):
        with self._carpeta() as d:
            doble = self._doble(d)
            orden = (f"add-generic-password -U -a token -s servicio -l etiqueta -w valor {doble.llavero}")
            self.assertEqual(self._llamar(doble, "-i", entrada=orden).returncode, 0)
            lectura = self._llamar(doble, "find-generic-password", "-a", "token", "-s", "servicio",
                                   "-w", doble.llavero)
            self.assertEqual((lectura.returncode, lectura.stdout), (0, "valor\n"))
            sin_w = self._llamar(doble, "find-generic-password", "-a", "token", "-s", "servicio",
                                 doble.llavero)
            self.assertEqual(sin_w.returncode, 0)
            self.assertNotIn("valor", sin_w.stdout)
            duplicado = self._llamar(
                doble, "-i",
                entrada=f"add-generic-password -a token -s servicio -l etiqueta -w otro {doble.llavero}")
            self.assertEqual(duplicado.returncode, entorno.CODIGO_DUPLICADO)
            self.assertEqual(self._llamar(doble, "delete-generic-password", "-a", "token",
                                          "-s", "servicio", doble.llavero).returncode, 0)
            self.assertEqual(self._llamar(doble, "delete-generic-password", "-a", "token",
                                          "-s", "servicio", doble.llavero).returncode,
                             entorno.CODIGO_NO_EXISTE)
            self.assertEqual(doble.ordenes()[:2], ["-i", "find-generic-password"])
            self.assertEqual([codigo for _, codigo in doble.codigos()],
                             [0, 0, 0, entorno.CODIGO_DUPLICADO, 0, entorno.CODIGO_NO_EXISTE])

    def test_bloqueado_responde_sin_interaccion_y_no_devuelve_valores(self):
        with self._carpeta() as d:
            doble = self._doble(d)
            doble.bloqueado = True
            orden = f"add-generic-password -U -a token -s servicio -l etiqueta -w valor {doble.llavero}"
            for respuesta in (self._llamar(doble, "-i", entrada=orden),
                              self._llamar(doble, "find-generic-password", "-a", "token",
                                           "-s", "servicio", "-w", doble.llavero),
                              self._llamar(doble, "delete-generic-password", "-a", "token",
                                           "-s", "servicio", doble.llavero)):
                self.assertEqual(respuesta.returncode, entorno.CODIGO_SIN_INTERACCION)
                self.assertEqual(respuesta.stdout, "")
            self.assertEqual(doble.elementos, {})

    def test_sin_respuesta_lanza_timeout_y_una_opcion_no_simulada_se_rechaza(self):
        with self._carpeta() as d:
            doble = self._doble(d)
            doble.sin_respuesta = True
            with self.assertRaises(subprocess.TimeoutExpired):
                self._llamar(doble, "find-generic-password", "-a", "token", "-s", "x", doble.llavero)
            doble.sin_respuesta = False
            with self.assertRaisesRegex(AssertionError, "no simulada"):
                self._llamar(doble, "find-generic-password", "-a", "token", "-s", "x",
                             "-Z", doble.llavero)
            with self.assertRaisesRegex(AssertionError, "repetida"):
                self._llamar(doble, "find-generic-password", "-a", "token", "-a", "otro",
                             "-s", "x", doble.llavero)
            with self.assertRaisesRegex(AssertionError, "no simulada"):
                self._llamar(doble, "unlock-keychain", doble.llavero)


class TestBinarios(unittest.TestCase):
    """`entorno.binarios`: `bin` del paquete en la disposición del repo, la instalada y con GESTOR_BIN."""

    def _disposicion(self, raiz, junto=False, padre=False):
        lib = os.path.join(raiz, "lib")
        os.makedirs(os.path.join(lib, "gestor_modelos"))
        if junto:
            os.makedirs(os.path.join(lib, "bin"))
        if padre:
            os.makedirs(os.path.join(raiz, "bin"))
        return lib

    def test_binarios_del_repositorio_usa_el_bin_junto_a_la_lib(self):
        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            lib = self._disposicion(d, junto=True)
            self.assertEqual(
                os.path.realpath(entorno.binarios(lib)),
                os.path.realpath(os.path.join(lib, "bin")),
            )

    def test_binarios_instalada_usa_el_bin_del_padre(self):
        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            lib = self._disposicion(d, padre=True)
            self.assertEqual(
                os.path.realpath(entorno.binarios(lib)),
                os.path.realpath(os.path.join(d, "bin")),
            )

    def test_binarios_con_las_dos_prefiere_el_bin_junto_a_la_lib(self):
        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            lib = self._disposicion(d, junto=True, padre=True)
            self.assertEqual(
                os.path.realpath(entorno.binarios(lib)),
                os.path.realpath(os.path.join(lib, "bin")),
            )

    def test_binarios_sin_ninguna_devuelve_la_ruta_instalada_esperada(self):
        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            lib = self._disposicion(d)
            self.assertEqual(
                os.path.realpath(entorno.binarios(lib)),
                os.path.realpath(os.path.join(d, "bin")),
            )

    def test_binarios_acepta_la_variable_de_entorno(self):
        with tempfile.TemporaryDirectory(prefix="entorno-") as d:
            lib = self._disposicion(d, junto=True, padre=True)
            otro = os.path.join(d, "otro-bin")
            with mock.patch.dict(os.environ, {"GESTOR_BIN": otro}):
                self.assertEqual(entorno.binarios(lib), otro)


if __name__ == "__main__":
    unittest.main()
