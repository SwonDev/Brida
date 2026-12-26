"""Regresiones de exclusión local para la semántica de flock de smbfs."""

from __future__ import annotations

import contextlib
import fcntl
import os
import py_compile
import tempfile
import threading
import types
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import (
    almacenamiento_config,
    artefactos_busqueda,
    aprovision_journal,
    mejora_prompt,
    migracion_estado,
    planes,
    puertos_prueba,
    suite_pruebas,
    util,
)
from gestor_modelos.pruebas import entorno


class TestCerrojosSinFlock(unittest.TestCase):
    """Simula smbfs: flock no excluye descriptores del mismo proceso."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=os.environ["BRIDA_TMP"])
        self.addCleanup(self.tmp.cleanup)

    @contextlib.contextmanager
    def _cerrojo_modulo(self, modulo, ruta):
        if modulo == "planes":
            with mock.patch.object(planes, "directorio", return_value=ruta):
                with planes._bloqueo():
                    yield
        elif modulo == "mejora_prompt":
            with mejora_prompt._bloqueo_proceso(ruta) as adquirido:
                self.assertTrue(adquirido)
                yield
        elif modulo == "artefactos_busqueda":
            with mock.patch.object(artefactos_busqueda, "_dir_estado", return_value=ruta):
                with artefactos_busqueda._cerrojo():
                    yield
        elif modulo == "aprovision_journal":
            with aprovision_journal._cerrojo(ruta, None):
                yield
        else:
            self.fail(f"módulo no previsto: {modulo}")

    def _comprobar_exclusion(self, modulo):
        ruta = os.path.join(self.tmp.name, modulo)
        dentro_primero = threading.Event()
        dentro_segundo = threading.Event()
        segundo_en_turno = threading.Event()
        liberar_primero = threading.Event()
        identidad_segundo = []
        errores = []
        hilos = []

        def cerrar_hilos():
            liberar_primero.set()
            for hilo in reversed(hilos):
                hilo.join(4)

        self.addCleanup(cerrar_hilos)

        def primero():
            try:
                with self._cerrojo_modulo(modulo, ruta):
                    dentro_primero.set()
                    if not liberar_primero.wait(3):
                        raise TimeoutError("el test no liberó el primer cerrojo")
            except BaseException as error:
                errores.append(error)

        def segundo():
            identidad_segundo.append(threading.get_ident())
            try:
                with self._cerrojo_modulo(modulo, ruta):
                    dentro_segundo.set()
            except BaseException as error:
                errores.append(error)

        with mock.patch.object(fcntl, "flock", return_value=None):
            tomar_turno = util.cerrojo._tomar_turno

            def observar_turno(cerrojo, limite=None):
                if identidad_segundo and threading.get_ident() == identidad_segundo[0]:
                    segundo_en_turno.set()
                return tomar_turno(cerrojo, limite)

            with mock.patch.object(util.cerrojo, "_tomar_turno", observar_turno):
                hilo_primero = threading.Thread(target=primero)
                hilos.append(hilo_primero)
                hilo_primero.start()
                self.assertTrue(dentro_primero.wait(2), "el primer hilo no tomó el cerrojo")
                hilo_segundo = threading.Thread(target=segundo)
                hilos.append(hilo_segundo)
                hilo_segundo.start()
                self.assertTrue(segundo_en_turno.wait(2), "el segundo hilo no llegó al turno local")
                self.assertFalse(
                    dentro_segundo.wait(0.15),
                    f"{modulo} dejó entrar el segundo hilo con flock sin efecto",
                )
                liberar_primero.set()
                self.assertTrue(dentro_segundo.wait(2), "el segundo hilo no avanzó al liberar el cerrojo")
                hilo_primero.join(4)
                hilo_segundo.join(4)

        self.assertFalse(errores, errores)
        self.assertFalse(hilo_primero.is_alive(), "el primer hilo quedó bloqueado")
        self.assertFalse(hilo_segundo.is_alive(), "el segundo hilo quedó bloqueado")

    def test_planes_serializa_con_flock_sin_efecto(self):
        self._comprobar_exclusion("planes")

    def test_mejora_prompt_serializa_con_flock_sin_efecto(self):
        self._comprobar_exclusion("mejora_prompt")

    def test_artefactos_busqueda_serializa_con_flock_sin_efecto(self):
        self._comprobar_exclusion("artefactos_busqueda")

    def test_journal_aprovisionamiento_serializa_con_flock_sin_efecto(self):
        self._comprobar_exclusion("aprovision_journal")


class TestRaizTemporalSuite(unittest.TestCase):
    def test_sin_brida_tmp_usa_tmp_del_checkout(self):
        raiz = Path("/checkout/local").resolve()
        self.assertEqual(suite_pruebas.ruta_brida_tmp({}, raiz), str(raiz / "tmp"))

    def test_rechaza_raiz_de_pruebas_smbfs_y_nfs(self):
        for tipo in ("smbfs", "nfs"):
            with self.subTest(tipo=tipo), self.assertRaisesRegex(RuntimeError, tipo):
                suite_pruebas.validar_raiz_temporal(
                    "/Volumes/DiscoExterno/tmp/pruebas-gestor",
                    [{"punto": "/Volumes/DiscoExterno", "tipo": tipo}],
                )

    def test_acepta_raiz_local(self):
        ruta = "/checkout/local/tmp/pruebas-gestor"
        self.assertEqual(
            suite_pruebas.validar_raiz_temporal(ruta, [{"punto": "/", "tipo": "apfs"}]),
            ruta,
        )

    def test_statfs_sin_tabla_rechaza_red_y_falla_si_no_hay_statfs(self):
        with mock.patch.object(almacenamiento_config, "montajes", return_value=[]):
            for tipo in (b"smbfs", b"nfs"):
                with self.subTest(tipo=tipo.decode()), \
                        self.assertRaisesRegex(RuntimeError, tipo.decode()):
                    with mock.patch.object(almacenamiento_config, "_leer_statfs",
                                           return_value=types.SimpleNamespace(f_fstypename=tipo)):
                        suite_pruebas.validar_raiz_temporal("/Volumes/DiscoExterno/tmp/pruebas-gestor")
            with self.assertRaisesRegex(RuntimeError, "No se pudo verificar"):
                with mock.patch.object(almacenamiento_config, "_leer_statfs", return_value=None):
                    suite_pruebas.validar_raiz_temporal("/Volumes/DiscoExterno/tmp/pruebas-gestor")

    def test_statfs_sin_tabla_acepta_un_filesystem_local(self):
        ruta = "/checkout/local/tmp/pruebas-gestor"
        with mock.patch.object(almacenamiento_config, "montajes", return_value=[]):
            with mock.patch.object(almacenamiento_config, "_leer_statfs",
                                   return_value=types.SimpleNamespace(f_fstypename=b"apfs")):
                self.assertEqual(suite_pruebas.validar_raiz_temporal(ruta), ruta)


class TestCerrojoConfiguracion(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=os.environ["BRIDA_TMP"])
        self.addCleanup(self.tmp.cleanup)

    def test_ofrece_no_bloqueante_y_rechaza_enlace_simbolico(self):
        with tempfile.TemporaryDirectory(dir=os.environ["BRIDA_TMP"]) as tmp:
            ruta = os.path.join(tmp, "cerrojo")
            with util.cerrojo(ruta, no_bloqueante=True) as cerrojo:
                self.assertTrue(cerrojo.adquirido)
                with util.cerrojo(ruta, no_bloqueante=True) as ocupado:
                    self.assertFalse(ocupado.adquirido)
            enlace = os.path.join(tmp, "enlace")
            os.symlink(ruta, enlace)
            with self.assertRaises(OSError):
                with util.cerrojo(enlace, no_seguir=True):
                    self.fail("no se debe seguir un enlace simbólico de cerrojo")

    def test_el_escaneo_usa_el_mismo_turno_sin_abrir_un_segundo_descriptor(self):
        carpeta = os.path.join(self.tmp.name, "estado")
        os.makedirs(carpeta)
        ruta = os.path.join(carpeta, "conv-abcdef12.lock")
        with mock.patch.object(fcntl, "flock", return_value=None):
            with util.cerrojo(ruta) as retenido:
                self.assertTrue(retenido.adquirido)
                self.assertEqual(migracion_estado._cerrojos_tomados(carpeta), ["conv-abcdef12.lock"])
        self.assertEqual(os.listdir(carpeta), ["conv-abcdef12.lock"])

    def test_cerrojo_de_solo_lectura_no_crea_archivos(self):
        ruta = os.path.join(self.tmp.name, "ausente.lock")
        with self.assertRaises(util.ErrorAperturaCerrojo):
            with util.cerrojo(ruta, crear=False, solo_lectura=True, no_seguir=True):
                self.fail("un lector de cerrojos no debe crear el archivo")
        self.assertFalse(os.path.exists(ruta))

    def test_consulta_de_puertos_reutiliza_el_turno_de_la_ruta(self):
        ruta = os.path.join(self.tmp.name, "puerto.lock")
        with mock.patch.object(fcntl, "flock", return_value=None):
            with util.cerrojo(ruta) as retenido:
                self.assertTrue(retenido.adquirido)
                self.assertTrue(puertos_prueba.candado_ocupado(ruta))
            self.assertFalse(puertos_prueba.candado_ocupado(ruta))


class TestScriptsDeBinParsean(unittest.TestCase):
    """Regresión del CLI: un error de indentación impedía analizar `modelos-control`; una comprobación que solo
    cubre `*.py` se pierde el script sin extensión. Aquí se compila con `py_compile` TODO script Python de
    `bin` (los de shebang python), para que esto no pueda volver a pasar."""

    def test_todos_los_scripts_python_de_bin_compilan(self):
        lib = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
        carpeta_bin = entorno.binarios(lib)
        self.assertTrue(os.path.isdir(carpeta_bin), f"no existe la carpeta bin: {carpeta_bin}")
        temporales = tempfile.TemporaryDirectory(dir=os.environ["BRIDA_TMP"])
        self.addCleanup(temporales.cleanup)
        errores = []
        compilados = 0
        for nombre in sorted(os.listdir(carpeta_bin)):
            ruta = os.path.join(carpeta_bin, nombre)
            if not os.path.isfile(ruta):
                continue
            with open(ruta, "rb") as archivo:
                if b"python" not in archivo.readline():
                    continue   # los scripts de shell (bash/zsh/sh) no son Python
            try:
                py_compile.compile(ruta, cfile=os.path.join(temporales.name, nombre + ".pyc"),
                                   doraise=True, quiet=1)
            except py_compile.PyCompileError as error:
                errores.append(f"{nombre}: {error}")
            compilados += 1
        self.assertGreater(compilados, 0, "no se encontró ningún script Python en la carpeta bin")
        self.assertEqual(errores, [], "scripts de bin que no parsean: " + "; ".join(errores))
