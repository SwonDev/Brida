"""Lo que puede y no puede hacer un programa de terceros dentro del recinto, medido desde dentro.

La sonda corre con la orden de producto, tanto la de un modelo como la de un motor. Solo consulta permisos y servicios:
no envía eventos, no lee la pantalla y no cambia nada.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import adaptador_generico, aislamiento, ejecutar_modelo as em, rutas   # noqa: E402
from gestor_modelos.pruebas.test_catalogo_operaciones import exigir_aislado   # noqa: E402

SONDA = r'''
import ctypes, json, os, pwd, sys, tempfile
marco = lambda n: ctypes.CDLL(f"/System/Library/Frameworks/{n}.framework/{n}")
sistema, cg, cf, io = ctypes.CDLL(None), marco("CoreGraphics"), marco("CoreFoundation"), marco("IOKit")
metal, objc = marco("Metal"), ctypes.CDLL("/usr/lib/libobjc.dylib")
P = ctypes.c_void_p
visto = {}

for lib, consulta in ((marco("ApplicationServices"), "AXIsProcessTrusted"), (cg, "CGPreflightPostEventAccess"),
                      (cg, "CGPreflightListenEventAccess"), (cg, "CGPreflightScreenCaptureAccess")):
    f = getattr(lib, consulta); f.restype = ctypes.c_bool
    visto[consulta] = f()
cg.CGWindowListCopyWindowInfo.restype = P
visto["ventanas"] = bool(cg.CGWindowListCopyWindowInfo(0, 0))

cf.CFStringCreateWithCString.restype, cf.CFStringCreateWithCString.argtypes = P, [P, ctypes.c_char_p, ctypes.c_uint32]
cadena = lambda s: cf.CFStringCreateWithCString(None, s.encode(), 0x08000100)
cf.CFPreferencesCopyKeyList.restype, cf.CFPreferencesCopyKeyList.argtypes = P, [P, P, P]
visto["preferencias"] = bool(cf.CFPreferencesCopyKeyList(cadena("com.apple.finder"),
    P.in_dll(cf, "kCFPreferencesCurrentUser"), P.in_dll(cf, "kCFPreferencesAnyHost")))

servicio = ctypes.c_uint.in_dll(sistema, "bootstrap_port").value
def llega(nombre):
    puerto = ctypes.c_uint(0)
    return sistema.bootstrap_look_up(servicio, nombre.encode(), ctypes.byref(puerto)) == 0
visto["servicios"] = [n for n in sys.argv[1].split(",") if llega(n)]

io.IOServiceMatching.restype, io.IOServiceGetMatchingService.argtypes = P, [ctypes.c_uint, P]
io.IOServiceOpen.argtypes = [ctypes.c_uint, ctypes.c_uint, ctypes.c_uint, ctypes.POINTER(ctypes.c_uint)]
teclado, conexion = io.IOServiceGetMatchingService(0, io.IOServiceMatching(b"IOHIDSystem")), ctypes.c_uint(0)
visto["teclado"] = bool(teclado) and io.IOServiceOpen(
    teclado, ctypes.c_uint.in_dll(sistema, "mach_task_self_").value, 1, ctypes.byref(conexion)) == 0

visto["responsable"] = sistema.responsibility_get_pid_responsible_for_pid(os.getpid()) == os.getpid()
visto["grupo"] = os.getpgrp() == os.getpid()

def lee(ruta):
    try: return bool(os.listdir(ruta)) or True
    except OSError: return False
visto["temporales"] = [r for r in ("/private/tmp", "/private/var/tmp", "/private/var/folders") if lee(r)]
visto["casa"] = lee(sys.argv[2])
visto["propios"] = lee(tempfile.gettempdir())
try: visto["usuario"] = bool(pwd.getpwuid(os.getuid()).pw_name)
except KeyError: visto["usuario"] = False

metal.MTLCreateSystemDefaultDevice.restype = P
gpu = metal.MTLCreateSystemDefaultDevice()
objc.sel_registerName.restype = objc.objc_getClass.restype = P
def envia(objeto, mensaje, *args):
    f = ctypes.CFUNCTYPE(P, P, P, *[P] * len(args))(("objc_msgSend", objc))
    return f(objeto, objc.sel_registerName(mensaje.encode()), *args)
visto["gpu"] = bool(gpu)
if gpu:
    codigo = cadena("#include <metal_stdlib>\nkernel void f(device float *x [[buffer(0)]], uint i [[thread_position_in_grid]]) { x[i] *= %d; }" % os.getpid())
    biblioteca = envia(gpu, "newLibraryWithSource:options:error:", codigo, None, None)
    funcion = biblioteca and envia(biblioteca, "newFunctionWithName:", cadena("f"))
    visto["compila"] = bool(funcion and envia(gpu, "newComputePipelineStateWithFunction:error:", funcion, None))
print(json.dumps(visto))
'''
SERVICIOS_VEDADOS = ("com.apple.tccd", "com.apple.tccd.system", "com.apple.windowserver.active", "com.apple.cfprefsd.agent",
                     "com.apple.cfprefsd.daemon", "com.apple.coreservices.launchservicesd", "com.apple.SecurityServer",
                     "com.apple.pasteboard.1", "com.apple.distributed_notifications@Uv3", "com.apple.hiservices-xpcservice")


class RecintoTests(unittest.TestCase):
    def setUp(self):
        exigir_aislado(self)
        self.datos = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.datos, True)
        os.makedirs(os.path.join(self.datos, "tmp"))
        self.sonda = os.path.join(self.datos, "sonda.py")
        Path(self.sonda).write_text(SONDA, encoding="utf-8")

    def medir(self, previa: list[str]) -> dict:
        r = subprocess.run([*previa, sys.executable, "-I", "-B", self.sonda, ",".join(SERVICIOS_VEDADOS), rutas.H],
                           env=em._entorno(self.datos), cwd=self.datos, capture_output=True, text=True, timeout=60,
                           process_group=0)
        self.assertEqual(r.returncode, 0, r.stderr[-800:])
        return json.loads(r.stdout)

    def test_nadie_de_dentro_usa_los_permisos_de_macos_de_brida(self):
        python = os.path.dirname(os.path.dirname(os.path.realpath(sys.executable)))
        recintos = {
            "modelo": aislamiento.orden(datos=self.datos, lectura={"PYTHON": python}, subprocesos=False),
            "motor": adaptador_generico.perfil(python, self.datos, self.datos, 20001)}
        for nombre, previa in recintos.items():
            with self.subTest(nombre):
                visto = self.medir(previa)
                for consulta in ("AXIsProcessTrusted", "CGPreflightPostEventAccess", "CGPreflightListenEventAccess",
                                 "CGPreflightScreenCaptureAccess", "ventanas", "preferencias", "teclado", "casa"):
                    self.assertFalse(visto[consulta], consulta)
                self.assertEqual(visto["servicios"], [])
                self.assertEqual(visto["temporales"], [])
                self.assertTrue(visto["responsable"], "macOS le atribuiría los permisos de la app que lo lanza")
                self.assertTrue(visto["grupo"], "sin su propio grupo no se le puede parar con sus hijos")
                self.assertTrue(visto["propios"])
                self.assertEqual(visto["usuario"], nombre == "motor")
                if visto["gpu"]:
                    self.assertTrue(visto["compila"], "la GPU no puede compilar dentro del recinto")

    def test_escribe_en_lo_suyo_y_no_en_el_terminal_de_otro_ni_cambia_su_carpeta(self):
        """Todo lo que intenta va a señuelos de la prueba, y siempre dentro del recinto."""
        extremo, aparte = os.openpty()
        self.addCleanup(os.close, extremo)
        self.addCleanup(os.close, aparte)
        ajena = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, ajena, True)
        previa = aislamiento.orden(datos=self.datos, lectura={})

        def dentro(guion: str) -> bool:
            return subprocess.run([*previa, "/bin/sh", "-c", guion, "sh", self.datos, os.ttyname(aparte), ajena],
                                  cwd=self.datos, capture_output=True, timeout=30).returncode == 0

        self.assertTrue(dentro('echo x > "$1/a" && /usr/bin/xattr -w user.prueba si "$1/a" '
                               '&& [ "$(/usr/bin/xattr -p user.prueba "$1/a")" = si ]'), "no puede usar sus archivos")
        self.assertFalse(dentro('echo FALSO > "$2"'), "escribe en el terminal de otro programa")
        self.assertFalse(dentro('rm -rf "$1"; ln -s "$3" "$1" && [ -L "$1" ]'), "cambia su carpeta por un enlace")
        self.assertTrue(os.path.isdir(self.datos) and not os.path.islink(self.datos))

    def test_la_sonda_ve_los_servicios_fuera_del_recinto(self):
        """Sin este contraste, una sonda rota daría por bueno cualquier recinto."""
        visto = self.medir([])
        self.assertIn("com.apple.cfprefsd.agent", visto["servicios"])
        self.assertTrue(visto["preferencias"] or visto["usuario"])

    def test_si_no_puede_renunciar_no_ejecuta_nada(self):
        lanzador = aislamiento.orden(datos=self.datos, lectura={})[:5]
        r = subprocess.run([*lanzador, "/no/existe"], capture_output=True, text=True, timeout=30)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("/no/existe", r.stderr)


class TestRaizDelRecinto(unittest.TestCase):
    def test_su_carpeta_no_se_cambia_por_un_enlace_ni_con_descarga(self):
        exigir_aislado(self)
        base = tempfile.mkdtemp(prefix="recinto-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, base, ignore_errors=True)
        datos, ajena = os.path.join(base, "datos"), os.path.join(base, "ajena")
        os.makedirs(datos)
        os.makedirs(ajena)
        guion = f'echo x > "{datos}/propio" && rm "{datos}/propio"; rmdir "{datos}"; mv "{datos}" "{base}/otra"; ln -s "{ajena}" "{datos}"'
        for descarga in (False, True):
            with self.subTest(descarga=descarga):
                subprocess.run([*aislamiento.orden(datos=datos, lectura={}, descarga=descarga), "/bin/sh", "-c", guion],
                               capture_output=True, timeout=60, cwd="/")
                self.assertTrue(os.path.isdir(datos) and not os.path.islink(datos))
                self.assertEqual(sorted(os.listdir(base)), ["ajena", "datos"])


if __name__ == "__main__":
    unittest.main()
