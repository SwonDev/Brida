# portabilidad: fixture sintético — la Brida que lanza el auxiliar es de mentira y vive en una carpeta temporal
"""«Acceso almacenamiento» tiene permiso para leer los discos: solo puede abrir órdenes de la Brida que lo instaló."""
from __future__ import annotations

import os
import plistlib
import re
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import acceso_almacenamiento as aa
from gestor_modelos import agentes_brida
from gestor_modelos import asistente_reparacion as ar
from gestor_modelos import rutas

ORDEN = '#!/bin/sh\necho "orden $*"\n/usr/bin/env\n'


def _programa(ruta: Path, texto: str = ORDEN) -> Path:
    ruta.parent.mkdir(parents=True, exist_ok=True)
    ruta.write_text(texto, encoding="utf-8")
    ruta.chmod(0o755)
    return ruta


class Auxiliar(unittest.TestCase):
    """El programa real, compilado una vez y firmado como en un Mac sin firma de equipo."""

    @classmethod
    def setUpClass(cls):
        temporal = tempfile.TemporaryDirectory(prefix="acceso discos ", dir=rutas.NVME_PRUEBAS)
        cls.addClassCleanup(temporal.cleanup)
        cls.raiz = Path(temporal.name).resolve()
        recursos = cls.raiz / "Brida ñ.app" / "Contents" / "Resources"
        cls.backend = recursos / "backend"
        cls.orden = _programa(cls.backend / "bin" / "modelos-descargas")
        cls.python = _programa(recursos / "python" / "bin" / "python3.15")
        (cls.python.parent / "python3").symlink_to("python3.15")
        with mock.patch.object(rutas, "BACKEND", str(cls.backend)), \
                mock.patch.object(aa.sys, "executable", str(cls.python.parent / "python3")):
            aa.crear_desde_cero(aa.ruta_bundle(str(cls.raiz)))
        cls.auxiliar = aa.ruta_ejecutable(str(cls.raiz))

    def _lanzar(self, *orden, **entorno):
        return subprocess.run([self.auxiliar, *map(str, orden)], capture_output=True, text=True, timeout=30,
                              env={**os.environ, **entorno})

    def test_abre_las_ordenes_de_su_brida(self):
        enlace = self.raiz / "bin" / "modelos-descargas"
        enlace.parent.mkdir()
        enlace.symlink_to(self.orden)
        for orden in (self.orden, enlace):
            r = self._lanzar(orden, "--pendientes", "dos palabras")
            self.assertEqual((r.returncode, r.stdout.splitlines()[0]), (0, "orden --pendientes dos palabras"), r.stderr)

    def test_abre_los_modulos_de_su_brida(self):
        for opciones in ((), ("-P", "-B")):
            r = self._lanzar(self.python.parent / "python3", *opciones, "-m", "gestor_modelos.generar", "--job", "x")
            self.assertEqual((r.returncode, r.stdout.splitlines()[0]),
                             (0, "orden -P -B -m gestor_modelos.generar --job x"), r.stderr)

    def test_no_abre_nada_mas(self):
        for otra in ("modelos-panel", "modelos-control", "mcode", "mcode-servidor"):
            _programa(self.backend / "bin" / otra)
        propias = self.backend / "bin"
        ajena = _programa(self.raiz / "Otra.app" / "Contents" / "Resources" / "backend" / "bin" / "modelos-descargas")
        otro_python = _programa(self.raiz / "Otra.app" / "Contents" / "Resources" / "python" / "bin" / "python3")
        intruso = self.backend / "bin" / "intruso"
        intruso.symlink_to("/bin/ls")
        self.addCleanup(intruso.unlink)
        modulo = ("-m", "gestor_modelos.generar")
        for orden in ([propias / "modelos-panel"], [propias / "mcode"], [propias / "modelos-control"],
                      [propias / "modelos-control", "app", "actualizar-motores"],
                      [propias / "mcode-servidor", "--conversion", "ejecutar"],
                      [self.python, "-m", "gestor_modelos.documentos"], ["/bin/ls", "/"], ["/bin/sh", "-c", "echo hola"], ["modelos-descargas"], [ajena], [intruso],
                      [self.backend / "bin"], [self.backend / "python-control"], [otro_python, *modulo], [self.python],
                      ["/usr/bin/python3", *modulo], [self.python, "-c", "print(1)"], [self.python, "/tmp/x.py"],
                      [self.python, "-m", "http.server"], [self.python, "-m", "gestor_modelos.../x"],
                      [self.python, "-X", "importtime", *modulo], [self.python, "-m"]):
            with self.subTest(orden=[str(o) for o in orden]):
                r = self._lanzar(*orden, PATH=str(self.orden.parent))
                self.assertIn(r.returncode, (77, 127), r.stdout)
                self.assertEqual(r.stdout, "")
                self.assertIn("acceso-almacenamiento: ", r.stderr)

    def test_la_orden_no_hereda_nada_de_quien_llama(self):
        r = self._lanzar(self.orden, PATH="/ajeno", HOME="/ajeno", PYTHONPATH="/ajeno", PYTHONSTARTUP="/ajeno",
                         GESTOR_LIB="/ajeno", GESTOR_BIN="/ajeno", BRIDA_CUALQUIERA="/ajeno", LANG="../ajeno",
                         BRIDA_IDIOMA_ORDEN="en")
        entorno = dict(linea.split("=", 1) for linea in r.stdout.splitlines()[1:])
        self.assertNotIn("ajeno", r.stdout)
        self.assertEqual({k: entorno[k] for k in ("PYTHONPATH", "BRIDA_ACCESO", "BRIDA_IDIOMA_ORDEN")},
                         {"PYTHONPATH": str(self.backend), "BRIDA_ACCESO": "1", "BRIDA_IDIOMA_ORDEN": "en"})
        self.assertTrue(entorno["PATH"].startswith("/usr/bin:/bin:/usr/sbin:/sbin:"), entorno["PATH"])
        self.assertFalse({"GESTOR_LIB", "GESTOR_BIN", "PYTHONSTARTUP", "BRIDA_CUALQUIERA", "LANG"} & set(entorno))

    @unittest.skipIf("disabled" in subprocess.run(["/usr/bin/csrutil", "status"], capture_output=True, text=True).stdout,
                     "sin la protección del sistema, macOS deja cargar código ajeno en cualquier programa")
    def test_no_se_le_puede_cargar_una_biblioteca(self):
        fuente = self.raiz / "ajena.c"
        fuente.write_text('#include <stdio.h>\n__attribute__((constructor)) static void f(void) { puts("cargada"); }\n',
                          encoding="utf-8")
        biblioteca = self.raiz / "ajena.dylib"
        subprocess.run(["/usr/bin/cc", "-dynamiclib", "-o", biblioteca, fuente], check=True, capture_output=True, timeout=60)
        r = self._lanzar("/bin/ls", DYLD_INSERT_LIBRARIES=str(biblioteca))
        self.assertEqual((r.returncode, r.stdout), (77, ""))

    def test_el_de_la_firma_no_se_fia_de_una_app_sin_ella(self):
        app = self.raiz / "firma" / "Acceso almacenamiento.app"
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "Info.plist").write_bytes(Path(aa.PLANTILLA_PLIST).read_bytes())
        programa = app / "Contents" / "MacOS" / aa.EJECUTABLE
        programa.write_bytes(Path(self.auxiliar).read_bytes())
        programa.chmod(0o755)
        aa._firmar_por_defecto(str(app))
        r = subprocess.run([programa, self.orden], capture_output=True, text=True, timeout=30)
        self.assertEqual((r.returncode, r.stdout), (77, ""))


class Ordenes(unittest.TestCase):
    """La lista cerrada del auxiliar es la de lo que Brida abre con él."""

    def test_la_lista_es_la_de_quien_lo_usa(self):
        backend = Path(rutas.BACKEND)
        fuente = Path(aa.FUENTE_C).read_text(encoding="utf-8")
        ordenes = set(re.findall(r'^    \{"([a-z-]+)", \{', fuente, re.M))
        modulos = set(re.findall(r'"(\w+)"', fuente[fuente.index("MODULOS[] = {"):].split("};")[0]))
        usadas, usados = {"mcode-servidor"}, set()
        paquete = backend / "gestor_modelos"
        for archivo in [*paquete.glob("*.py"), *paquete.glob("servidor/*.py"),
                        *(p for p in (backend / "bin").iterdir() if p.is_file())]:
            texto = archivo.read_text(encoding="utf-8")
            usados |= set(re.findall(r'reversibles\._lanzar\(jid, "gestor_modelos\.(\w+)"', texto))
            if "ACCESO" not in texto and "acceso_instalado" not in texto:
                continue
            usadas |= set(re.findall(r'(?:\*lanzador,|\*_lanzador_acceso\(\),|\[rutas\.ACCESO,|_lanzar_detached\(\[) ?'
                                     r'_?rutas\.orden_propia\("([a-z-]+)"', texto))
            usados |= set(re.findall(r'(?:\*lanzador, \*|_lanzar_detached\()_?rutas\.orden_python\("gestor_modelos\.(\w+)"', texto))
            usados |= set(re.findall(r'\*lanzador, sys\.executable, "-m", "gestor_modelos\.(\w+)"', texto))
            # `reversibles._lanzar` abre su propio módulo; el que le digan se busca arriba, en todos los archivos.
            usados |= set(re.findall(r'def _lanzar\(jid: str, modulo: str = "gestor_modelos\.(\w+)"', texto))
            if re.search(r"\[ACCESO, script\]|\[rutas\.ACCESO, script\]", texto):
                usadas |= set(re.findall(r'script = _?rutas\.orden_propia\("([a-z-]+)"\)', texto))
        for nombre in (*agentes_brida.FIJAS, *agentes_brida.INSTANCIAS, *agentes_brida.OTRAS):
            programa = agentes_brida.deseada(nombre)["ProgramArguments"]
            usadas.add(os.path.basename(next(a for a in programa if os.sep in a and "Acceso" not in a)))
        self.assertEqual((ordenes, modulos), (usadas, usados))

    def test_lo_que_se_ejecuta_con_el_permiso_es_de_brida(self):
        propio = os.path.join(rutas.RUNTIMES, "omlx", "0.9", "omlx")
        spec = rutas.estado("prueba.json")
        self.assertIsNone(rutas.argumento_ajeno(["--servir-modelo", "m", "--binario", "/tmp/x"]), "sin el permiso no se mira")
        with mock.patch.dict(os.environ, {"BRIDA_ACCESO": "1"}):
            for argumentos in (["--servir-modelo", "m", "--binario", propio], ["--probar-spec", spec], ["--parar"]):
                self.assertIsNone(rutas.argumento_ajeno(argumentos), argumentos)
            for argumentos in (["--binario", "/tmp/x"], ["--binario", f"{propio}/../../../../x"], ["--probar-spec", "/tmp/x.json"],
                               ["--binario"], ["--binario", "~/x"], ["--binario", os.path.relpath(propio)]):
                self.assertIsNotNone(rutas.argumento_ajeno(argumentos), argumentos)
            r = subprocess.run([rutas.orden_propia("mcode-servidor"), "--servir-modelo", "m", "--puerto", "1", "--binario", "/tmp/x"],
                               capture_output=True, text=True, timeout=60)
        self.assertEqual((r.returncode, r.stdout), (77, ""), r.stderr)


class Instalacion(unittest.TestCase):
    """Un auxiliar anterior no se cambia sin que la persona lo pida: con otro programa, macOS retira el permiso."""

    def setUp(self):
        temporal = tempfile.TemporaryDirectory(prefix="acceso-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(temporal.cleanup)
        self.home = Path(temporal.name).resolve()
        self.agentes = self.home / "Library" / "LaunchAgents"
        self.agentes.mkdir(parents=True)
        for nombre, doble in (("_compilar_por_defecto", lambda _c, destino: _programa(Path(destino), "nuevo")),
                              ("_firmar_por_defecto", lambda _app: None)):
            parche = mock.patch.object(aa, nombre, doble)
            parche.start()
            self.addCleanup(parche.stop)

    def _instalar(self, **datos) -> Path:
        ejecutable = _programa(Path(aa.ruta_ejecutable(str(self.home))), "anterior")
        with open(aa.PLANTILLA_PLIST, "rb") as f:
            info = {**plistlib.load(f), **datos}
        (ejecutable.parents[1] / "Info.plist").write_bytes(plistlib.dumps({k: v for k, v in info.items() if v}))
        return ejecutable

    def _asegurar(self) -> dict:
        return aa.asegurar_auxiliar(home=str(self.home), launchagents_dir=str(self.agentes),
                                    ejecutar_launchctl=lambda _a: subprocess.CompletedProcess([], 1, "", ""))

    def test_uno_anterior_se_conserva_y_se_avisa(self):
        ejecutable = self._instalar(BridaInstalacion=None)
        res = self._asegurar()
        self.assertEqual((res["accion"], res["aviso_permiso"], res["ejecutable"]), ("ya_existente", None, str(ejecutable)))
        self.assertEqual(ejecutable.read_text(), "anterior")
        self.assertEqual(aa.por_renovar(str(self.home)), "sin_restringir")
        self.assertEqual(rutas.acceso_instalado(str(self.home)), str(ejecutable))

    def test_renovar_y_volver_atras(self):
        ejecutable = self._instalar(BridaInstalacion=None)
        aa.renovar(str(self.home))
        self.assertEqual(ejecutable.read_text(), "nuevo")
        self.assertIsNone(aa.por_renovar(str(self.home)))
        aa.restaurar(str(self.home))
        self.assertEqual(ejecutable.read_text(), "anterior")
        with self.assertRaises(aa.ErrorAuxiliar):
            aa.restaurar(str(self.home))

    def test_si_no_se_puede_renovar_queda_el_que_habia(self):
        ejecutable = self._instalar(BridaInstalacion=None)
        with mock.patch.object(aa, "_firmar_por_defecto", side_effect=aa.ErrorAuxiliar("sin firma")), \
                self.assertRaises(aa.ErrorAuxiliar):
            aa.renovar(str(self.home))
        self.assertEqual(ejecutable.read_text(), "anterior")

    def test_el_anterior_no_se_guarda_para_siempre(self):
        self._instalar(BridaInstalacion=None)
        aa.renovar(str(self.home))
        respaldo = Path(aa._respaldo(str(self.home)))
        self._asegurar()
        self.assertTrue(respaldo.is_dir())
        os.utime(respaldo, (time.time() - aa.VIDA_RESPALDO_S - 60,) * 2)
        self._asegurar()
        self.assertFalse(respaldo.exists())

    def test_el_de_una_brida_que_ya_no_esta_se_rehace(self):
        ejecutable = self._instalar(BridaInstalacion=str(self.home / "no-esta"))
        res = self._asegurar()
        self.assertEqual((res["accion"], ejecutable.read_text()), ("renovado", "nuevo"))
        self.assertIsNotNone(res["aviso_permiso"])
        self.assertEqual(rutas.instalacion_del_acceso(str(ejecutable)), rutas.BACKEND)

    def test_el_de_otra_brida_ni_se_toca_ni_se_usa(self):
        otra = self.home / "Otra.app" / "Contents" / "Resources" / "backend"
        otra.mkdir(parents=True)
        for instalacion in (str(otra), "firma"):
            ejecutable = self._instalar(BridaInstalacion=instalacion)
            res = self._asegurar()
            self.assertEqual((res["accion"], res["ejecutable"], ejecutable.read_text()), ("ya_existente", "", "anterior"))
            self.assertEqual(rutas.acceso_instalado(str(self.home)), "")
        with mock.patch.object(rutas, "BACKEND", "/Applications/Brida.app/Contents/Resources/backend"):
            self.assertEqual(rutas.acceso_instalado(str(self.home)), str(ejecutable))

    def test_el_de_otra_version_se_ofrece_renovar_si_macos_retiraria_el_permiso(self):
        ejecutable = self._instalar(BridaInstalacion=rutas.BACKEND, BridaHuella="antigua")
        self.assertEqual(aa.por_renovar(str(self.home)), "desfasado")
        res = self._asegurar()
        self.assertEqual((res["accion"], ejecutable.read_text()), ("ya_existente", "anterior"))
        aa.renovar(str(self.home))
        self.assertIsNone(aa.por_renovar(str(self.home)))

    def test_con_la_misma_firma_se_pone_al_dia_solo(self):
        """macOS reconoce al nuevo por el mismo requisito: el permiso que dio la persona sigue valiendo."""
        incluido = self._incluir()
        ejecutable = self._instalar(BridaInstalacion="firma", BridaHuella="antigua")
        app = aa.ruta_bundle(str(self.home))
        with mock.patch.object(aa, "_incluido", lambda: str(incluido)), \
                mock.patch.object(aa, "_firmado_por_equipo", lambda _app: True), \
                mock.patch.object(rutas, "BACKEND", "/Applications/Brida.app/Contents/Resources/backend"):
            for requisitos, accion, texto in (({app: "uno", str(incluido): "otro"}, "ya_existente", "anterior"),
                                              ({app: None, str(incluido): None}, "ya_existente", "anterior"),
                                              ({app: "uno", str(incluido): "uno"}, "actualizado", "de la app")):
                with self.subTest(requisitos=requisitos), mock.patch.object(aa, "_requisito", requisitos.get):
                    res = self._asegurar()
                    self.assertEqual((res["accion"], res["aviso_permiso"], ejecutable.read_text()), (accion, None, texto))
            self.assertIsNone(aa.por_renovar(str(self.home)))

    def test_un_programa_sin_firma_de_equipo_no_conserva_el_permiso(self):
        copia = self.home / "copia"
        copia.write_bytes(Path("/bin/ls").read_bytes())
        subprocess.run(["/usr/bin/codesign", "--force", "-s", "-", copia], check=True, capture_output=True, timeout=60)
        self.assertIsNone(aa._requisito(str(copia)))
        self.assertIn("identifier", aa._requisito("/bin/ls"))

    def _incluir(self) -> Path:
        incluido = self.home / "app" / "Acceso almacenamiento.app"
        _programa(incluido / "Contents" / "MacOS" / aa.EJECUTABLE, "de la app")
        with open(aa.PLANTILLA_PLIST, "rb") as f:
            info = {**plistlib.load(f), "BridaHuella": aa._huella_fuente()}
        (incluido / "Contents" / "Info.plist").write_bytes(plistlib.dumps(info))
        return incluido

    def test_el_firmado_por_el_equipo_se_copia_sin_volver_a_firmarlo(self):
        incluido = self._incluir()
        with mock.patch.object(aa, "_incluido", lambda: str(incluido)), \
                mock.patch.object(aa, "_firmado_por_equipo", lambda _app: True), \
                mock.patch.object(aa, "_firmar_por_defecto") as firmar:
            self._asegurar()
        firmar.assert_not_called()
        ejecutable = aa.ruta_ejecutable(str(self.home))
        self.assertEqual((Path(ejecutable).read_text(), rutas.instalacion_del_acceso(ejecutable)), ("de la app", "firma"))


class AppAlterada(unittest.TestCase):
    """Con un archivo de Brida.app cambiado, el auxiliar rechaza todas sus tareas: Brida lo nota y sigue sin él."""

    def setUp(self):
        temporal = tempfile.TemporaryDirectory(prefix="app alterada ", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(temporal.cleanup)
        raiz = Path(temporal.name).resolve()
        self.app = raiz / "Brida.app"
        self.backend = self.app / "Contents" / "Resources" / "backend"
        self.orden = _programa(self.backend / "bin" / "modelos-descargas")
        self.ejecutable = Path(rutas.acceso(str(raiz)))
        self.codigo(0)
        (self.ejecutable.parents[1] / "Info.plist").write_bytes(plistlib.dumps({"BridaInstalacion": "firma"}))
        for objeto, nombre, valor in ((rutas, "H", str(raiz)), (rutas, "BACKEND", str(self.backend)),
                                      (rutas, "app_contenedora", lambda: str(self.app)),
                                      (rutas, "marca_acceso_rechazado", lambda: str(raiz / "rechazado.json")),
                                      (rutas, "orden_propia", lambda n: str(self.backend / "bin" / n))):
            p = mock.patch.object(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    def codigo(self, salida: int) -> None:
        _programa(self.ejecutable, f"#!/bin/sh\nexit {salida}\n")

    def test_se_deja_de_usar_y_se_vuelve_a_usar_al_arreglar_la_app(self):
        self.assertTrue(aa.comprobar_apertura())
        self.assertEqual(rutas.acceso_instalado(), str(self.ejecutable))
        self.codigo(aa.RECHAZADA)
        self.assertFalse(aa.comprobar_apertura())
        self.assertEqual(rutas.acceso_instalado(), "", "las tareas corren sin él")
        averia = ar.diagnosticar(codigo="acceso_por_renovar")["diagnosticos"][0]
        self.assertEqual((averia["titulo"], averia["reparable"]), ("Falta o ha cambiado un archivo de Brida", False))
        self.assertIn("Vuelve a descargar Brida", averia["causa_probable"])
        self.codigo(0)
        self.assertTrue(aa.comprobar_apertura())
        self.assertEqual(rutas.acceso_instalado(), str(self.ejecutable))

    def test_una_brida_nueva_no_hereda_el_rechazo(self):
        self.codigo(aa.RECHAZADA)
        aa.comprobar_apertura()
        self.app.rename(self.app.with_name("Brida anterior.app"))
        self.backend.mkdir(parents=True)
        self.assertEqual(rutas.acceso_instalado(), str(self.ejecutable))

    def test_otro_fallo_no_cuenta_como_rechazo(self):
        self.codigo(1)
        self.assertTrue(aa.comprobar_apertura())
        self.assertFalse(rutas.acceso_rechazado())


class Averia(unittest.TestCase):
    """Renovarlo es una reparación que se ofrece en Avisos: la persona ve antes que macOS volverá a pedir el permiso."""

    def _entorno(self, motivo: str | None) -> ar.Entorno:
        e = ar.Entorno()
        e.acceso_por_renovar = lambda: motivo
        return e

    def test_se_ofrece_con_su_aviso(self):
        plan = ar.plan_reparacion(ar.id_instancia("acceso_por_renovar", "acceso"), entorno=self._entorno("sin_restringir"))
        self.assertEqual((plan["estado"], plan["descarga"]), ("preparado", None), plan)
        self.assertEqual([p["accion"] for p in plan["pasos"] + plan["deshace"]], ["acceso.renovar", "acceso.restaurar"])
        self.assertIn("macOS", plan["pasos"][0]["resumen"])

    def test_dice_por_que(self):
        causas = [ar.diagnosticar(codigo="acceso_por_renovar", entorno=self._entorno(m))["diagnosticos"][0]["causa_probable"]
                  for m in ("sin_restringir", "desfasado")]
        self.assertIn("cualquier programa", causas[0])
        self.assertIn("tareas nuevas", causas[1])

    def test_con_el_nuevo_no_hay_nada_que_arreglar(self):
        self.assertEqual(ar.diagnosticar(codigo="acceso_por_renovar", entorno=self._entorno(None))["diagnosticos"], [])


if __name__ == "__main__":
    unittest.main()
