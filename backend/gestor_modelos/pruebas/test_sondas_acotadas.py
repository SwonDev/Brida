"""Sondas acotadas: importar sin red y nada colgado por `access()` en smbfs.

Casos:
- Importar `rutas` (y `perfil_sistema`, con `perfil()`) en un proceso nuevo con trampas de socket puestas ANTES: ninguna
  conexión, ni con la tabla real ni con un montaje SMB inyectado.
- `access()` colgado no bloquea nada: la escritura se comprueba con un temporal propio y la lectura listando.
- La sonda colgada devuelve «lento» en su plazo, no apila hilos y se queda en caché poco tiempo; el error es tipado.
- Ningún módulo del producto vuelve a usar `access()` sobre carpetas de datos (solo `X_OK` de programas, enumerados).
- Sin inanición. Ocho carpetas colgadas en un montaje muerto no dejan sin sondas al disco local; un error de transporte
  sale «lento» y no «sin permiso»; los temporales de sonda que dejó un proceso caído se barren.
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import almacenamiento_config as ac, primera_ejecucion, rutas  # noqa: E402

TRAMPAS = r"""
import json, os, socket, sys
abiertas = []
def trampa(nombre):
    def funcion(*a, **k):
        abiertas.append(nombre)
        raise OSError("trampa de socket: " + nombre)
    return funcion
for nombre in ("connect", "connect_ex"):
    setattr(socket.socket, nombre, trampa(nombre))
socket.create_connection = trampa("create_connection")
socket.getaddrinfo = trampa("getaddrinfo")
"""

IMPORTAR_TODO = TRAMPAS + r"""
import importlib
sys.path.insert(0, sys.argv[2])
importlib.import_module("gestor_modelos.rutas")
comprobado = ["rutas"]
if sys.argv[1] == "perfil":
    importlib.import_module("gestor_modelos.perfil_sistema").perfil()
    comprobado.append("perfil_sistema.perfil")
print(json.dumps({"abiertas": abiertas, "comprobado": comprobado}))
"""

# Montaje SMB inyectado antes de importar: el paquete se registra sin su `__init__` para poner la tabla primero.
IMPORTAR_CON_SMB = TRAMPAS + r"""
import importlib, types
lib, base = sys.argv[1], sys.argv[2]
paquete = types.ModuleType("gestor_modelos")
paquete.__path__ = [os.path.join(lib, "gestor_modelos")]
sys.modules["gestor_modelos"] = paquete
ac = importlib.import_module("gestor_modelos.almacenamiento_config")
smb = os.path.join(base, "BibliotecaCompartida")
ac.montajes = lambda: [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                       {"punto": smb, "tipo": "smbfs", "origen": "//u@192.0.2.10/BibliotecaCompartida"}]
ac._GETFSSTAT = object()
rutas = importlib.import_module("gestor_modelos.rutas")
nvme = rutas._detectar_nvme(raiz_volumenes=base, verificar_montaje=lambda r: True)
print(json.dumps({"abiertas": abiertas, "nvme": nvme}))
"""


def _entorno(base: str) -> dict:
    return {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.path.join(base, "home"),
            "BRIDA_CONFIG_DIR": os.path.join(base, "config"),
            "BRIDA_ALMACENAMIENTO_CONFIG": os.path.join(base, "almacenamiento.json"),
            "BRIDA_TMP": os.path.join(base, "tmp"), "PYTHONDONTWRITEBYTECODE": "1"}


class TestImportarSinRed(unittest.TestCase):
    def setUp(self):
        self.base = os.path.realpath(tempfile.mkdtemp(prefix="r2-sin-red-", dir=rutas.PRUEBA or None))
        self.addCleanup(shutil.rmtree, self.base, True)
        os.makedirs(os.path.join(self.base, "home"))

    def _correr(self, codigo, *argumentos):
        r = subprocess.run([sys.executable, "-I", "-B", "-c", codigo, *argumentos], cwd=self.base, capture_output=True,
                           text=True, env=_entorno(self.base), timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        return json.loads(r.stdout.strip().splitlines()[-1])

    def test_importar_rutas_no_abre_sockets_con_la_tabla_real(self):
        self.assertEqual(self._correr(IMPORTAR_TODO, "rutas", LIB)["abiertas"], [])

    @unittest.skipUnless(importlib.util.find_spec("gestor_modelos.perfil_sistema"),
                         "perfil_sistema aún no está en este árbol")
    def test_importar_perfil_sistema_y_perfil_no_abren_sockets(self):
        salida = self._correr(IMPORTAR_TODO, "perfil", LIB)
        self.assertEqual((salida["abiertas"], salida["comprobado"]), ([], ["rutas", "perfil_sistema.perfil"]))

    def test_un_montaje_smb_se_detecta_sin_abrir_sockets(self):
        os.makedirs(os.path.join(self.base, "BibliotecaCompartida", "AI"))
        salida = self._correr(IMPORTAR_CON_SMB, LIB, self.base)
        self.assertEqual(salida, {"abiertas": [], "nvme": os.path.join(self.base, "BibliotecaCompartida", "AI")})


class _Sondas(unittest.TestCase):
    def setUp(self):
        self.carpeta = os.path.realpath(tempfile.mkdtemp(prefix="r2-sonda-", dir=rutas.PRUEBA or None))
        self.addCleanup(shutil.rmtree, self.carpeta, True)
        self.liberar = threading.Event()
        rutas._SONDAS.clear()
        rutas._BARRIDAS.clear()
        self.addCleanup(self._soltar)

    def _soltar(self):
        self.liberar.set()
        limite = time.monotonic() + 5
        while rutas._EN_VUELO and time.monotonic() < limite:
            time.sleep(0.01)
        rutas._SONDAS.clear()

    def _colgar(self, objetivo, nombre):
        def colgada(*a, **k):
            self.liberar.wait(30)
            raise AssertionError(f"{nombre} no debía llamarse")
        parche = mock.patch.object(objetivo, nombre, side_effect=colgada)
        parche.start()
        self.addCleanup(parche.stop)


class TestAccessColgado(_Sondas):
    """Con `access()` colgado (como en smbfs), escribir, leer y medir siguen respondiendo al momento."""

    def test_nada_usa_access_en_carpetas_de_datos(self):
        self._colgar(os, "access")
        inicio = time.monotonic()
        self.assertEqual(rutas.sonda_escritura(self.carpeta), rutas.SI)
        self.assertEqual(rutas.sonda_lectura(self.carpeta), rutas.SI)
        self.assertTrue(primera_ejecucion._espacio(self.carpeta)["escribible"])
        self.assertEqual(rutas._normalizar_raiz("generaciones", os.path.join(self.carpeta, "salidas")),
                         os.path.join(self.carpeta, "salidas"))
        self.assertLess(time.monotonic() - inicio, 1.0)
        self.assertEqual(sorted(os.listdir(self.carpeta)), [])   # el temporal propio se borra

    def test_ningun_modulo_vuelve_a_usar_access_salvo_en_programas(self):
        """Solo quedan `access(..., X_OK)` sobre programas y la rama local de `permiso_ruta` (rutas.py): las rutas
        locales se resuelven con `os.access` directo y las de red con los bits de modo de `stat_acotado`. Cualquier
        otro `os.access` en el producto es una regresión del fallo de smbfs."""
        raiz = Path(LIB, "gestor_modelos")
        usos = []
        for archivo in sorted(raiz.glob("*.py")):
            for numero, linea in enumerate(archivo.read_text(encoding="utf-8").splitlines(), 1):
                if re.search(r"(?<![`\w.])os\.access\(", linea):   # código, no la mención entre comillas
                    usos.append((archivo.name, numero, linea.strip()))
        locales = [u for u in usos if u[0] == "rutas.py" and "os.access(real, permiso)" in u[2]]
        self.assertEqual(len(locales), 1, "la rama local de permiso_ruta es el único os.access no X_OK permitido")
        sin_x_ok = [u for u in usos if "os.X_OK)" not in u[2] and u not in locales]
        self.assertEqual(sin_x_ok, [])


class TestSondaColgada(_Sondas):
    def test_vence_el_plazo_sin_apilar_hilos(self):
        self._colgar(os, "open")
        inicio = time.monotonic()
        self.assertEqual(rutas.sonda_escritura(self.carpeta), rutas.LENTO)
        self.assertLess(time.monotonic() - inicio, rutas.PLAZO_ESCRITURA_S + 0.5)
        hilos = threading.active_count()
        inicio = time.monotonic()
        self.assertEqual(rutas.sonda_escritura(self.carpeta), rutas.LENTO)   # la anterior sigue en vuelo
        self.assertLess(time.monotonic() - inicio, 0.2)
        self.assertEqual(threading.active_count(), hilos)

    def test_la_sonda_de_archivo_lee_lo_legible_y_vence_el_plazo(self):
        legible = os.path.join(self.carpeta, "legible")
        with open(legible, "w", encoding="utf-8") as f:
            f.write("hola")
        self.assertEqual(rutas.sonda_lectura_archivo(legible), rutas.SI)
        colgado = os.path.join(self.carpeta, "colgado")
        self._colgar(rutas, "_abrir_archivo")
        inicio = time.monotonic()
        self.assertEqual(rutas.sonda_lectura_archivo(colgado), rutas.LENTO)
        self.assertLess(time.monotonic() - inicio, rutas.PLAZO_SONDA_S + 0.5)
        self.assertEqual(rutas.sonda_lectura_archivo(colgado), rutas.LENTO)   # dentro del TTL, sin reintentar

    def test_el_error_es_tipado_y_dice_lento_o_no_accesible(self):
        error = rutas.VolumenLento("/Volumes/BibliotecaCompartida/AI")
        self.assertIsInstance(error, OSError)
        self.assertEqual(error.codigo, "volumen_lento")
        self.assertIn("lento", error.strerror)
        self.assertIn("desconectado", error.strerror)

    def test_la_respuesta_se_guarda_poco_tiempo(self):
        self.assertEqual(rutas.sonda_escritura(self.carpeta), rutas.SI)
        self._colgar(os, "open")
        self.assertEqual(rutas.sonda_escritura(self.carpeta), rutas.SI)   # dentro del TTL, sin tocar la carpeta
        with mock.patch.object(rutas.time, "monotonic", return_value=time.monotonic() + rutas._TTL_SONDA_S + 1):
            self.assertEqual(rutas.sonda_escritura(self.carpeta), rutas.LENTO)

    def test_primera_ejecucion_rechaza_un_volumen_lento_con_su_codigo(self):
        self._colgar(os, "open")
        raices = {clave: os.path.join(self.carpeta, clave) for clave in rutas.CLAVES_RAICES}
        config = os.path.join(self.carpeta, "config", "raices.json")
        with mock.patch.object(primera_ejecucion, "_accesible", return_value=True), \
                mock.patch.object(rutas, "protege_disco_interno", return_value=False):
            salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices}, ruta_config=config)
        self.assertEqual(salida["error"]["codigo"], "volumen_lento")
        self.assertFalse(os.path.exists(config))


class TestSinInanicion(_Sondas):
    """Un montaje colgado no agota las sondas de los demás discos."""

    def setUp(self):
        super().setUp()
        self.muerto = os.path.join(self.carpeta, "Muerto")
        self.local = os.path.join(self.carpeta, "local")
        os.makedirs(self.local)
        stat_real, open_real = os.stat, os.open

        def colgar_si_muerto(real):
            def funcion(ruta, *a, **k):
                if str(ruta).startswith(self.muerto):
                    self.liberar.wait(30)
                    raise OSError(5, "liberada")
                return real(ruta, *a, **k)
            return funcion

        for parche in (mock.patch.object(os, "stat", side_effect=colgar_si_muerto(stat_real)),
                       mock.patch.object(os, "open", side_effect=colgar_si_muerto(open_real))):
            parche.start()
            self.addCleanup(parche.stop)
        self.addCleanup(ac._vaciar_cache)

    def _tabla(self, tipo):
        tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                 {"punto": self.muerto, "tipo": tipo, "origen": "//u@192.0.2.9/Muerto" if tipo == "smbfs" else "x"}]
        for parche in (mock.patch.object(ac, "montajes", return_value=tabla),
                       mock.patch.object(ac, "_GETFSSTAT", object())):
            parche.start()
            self.addCleanup(parche.stop)

    def _ocho_carpetas_colgadas(self):
        return [rutas.sonda_escritura(os.path.join(self.muerto, f"h{i}", "l")) for i in range(8)]

    def test_un_recurso_de_red_caido_cuesta_un_hilo_y_el_disco_local_sigue_en_si(self):
        self._tabla("smbfs")
        hilos = threading.active_count()
        inicio = time.monotonic()
        self.assertEqual(self._ocho_carpetas_colgadas(), [rutas.LENTO] * 8)
        self.assertLess(time.monotonic() - inicio, rutas.PLAZO_SONDA_S + 0.8)   # un plazo, no ocho
        self.assertLessEqual(threading.active_count() - hilos, 1)              # solo el `stat` del punto de montaje
        self.assertEqual(rutas.sonda_escritura(self.local), rutas.SI)
        raices = {clave: os.path.join(self.local, clave) for clave in rutas.CLAVES_RAICES}
        with mock.patch.object(rutas, "protege_disco_interno", return_value=False):
            salida = primera_ejecucion.guardar({"confirmado": True, "raices": raices},
                                               ruta_config=os.path.join(self.local, "config", "raices.json"))
        self.assertEqual(salida["estado"], "ok", salida)

    def test_un_disco_local_colgado_tiene_su_propio_tope(self):
        self._tabla("apfs")   # p. ej. un USB que deja de contestar: sin punto de red que sondear antes
        resultados = self._ocho_carpetas_colgadas()
        self.assertEqual(resultados, [rutas.LENTO] * 8)
        self.assertEqual(rutas._VUELO_POR_MONTAJE.get(self.muerto), rutas._MAX_SONDAS_POR_MONTAJE)
        self.assertEqual(rutas.sonda_escritura(self.local), rutas.SI)
        self.assertEqual(rutas.sonda_lectura(self.local), rutas.SI)


class TestErroresYRestos(_Sondas):
    def test_un_error_de_transporte_es_lento_y_no_sin_permiso(self):
        """La lista de errores de transporte es la de `almacenamiento_config` (incluye ECONNRESET)."""
        import errno

        for numero in (errno.ECONNRESET, errno.ENETUNREACH, errno.EIO):
            def falla(_ruta, numero=numero):
                raise OSError(numero, "transporte")
            self.assertEqual(rutas._sonda(f"prueba-{numero}", self.carpeta, falla, 1.0), rutas.LENTO, numero)
        self.assertEqual(rutas._sonda("prueba-permiso", self.carpeta,
                                      lambda _r: (_ for _ in ()).throw(PermissionError(13, "no")), 1.0), rutas.NO)

    def test_se_barren_los_temporales_viejos_y_solo_esos(self):
        """Un proceso que sale entre crear y borrar deja un `.brida-sonda-*`; la siguiente sonda lo barre."""
        viejo, reciente = (os.path.join(self.carpeta, f".brida-sonda-{n}") for n in ("viejo", "reciente"))
        ajeno = os.path.join(self.carpeta, "datos-del-usuario")
        for ruta in (viejo, reciente, ajeno):
            Path(ruta).write_text("x")
        hace_dos_horas = time.time() - 7200
        for ruta in (viejo, ajeno):
            os.utime(ruta, (hace_dos_horas, hace_dos_horas))
        enlace = os.path.join(self.carpeta, ".brida-sonda-enlace")
        os.symlink(ajeno, enlace)
        os.utime(enlace, (hace_dos_horas, hace_dos_horas), follow_symlinks=False)
        self.assertEqual(rutas.sonda_escritura(self.carpeta), rutas.SI)
        self.assertEqual(sorted(os.listdir(self.carpeta)),
                         [".brida-sonda-enlace", ".brida-sonda-reciente", "datos-del-usuario"])


if __name__ == "__main__":
    unittest.main()
