"""Ningún `os.access` puede colgar Brida en un volumen de red.

Casos:
- Importar `rutas`, `gguf_locales` y ejecutar `mcode-catalogo --ver` termina en menos de 10 s con un `os.access`
  bloqueante sobre un montaje SMB simulado; ningún subdirectorio ilegible vacía el escaneo GGUF.
- La mutación que devuelve `os.access` a una ruta de red hace saltar la trampa (ACCESS_BLOQUEADO).
- Ollama sin `manifests/` no propone limpiar blobs; `permiso_ruta` no da falsos LENTO en local, rechaza un archivo
  remoto con modo 000 y no admite W_OK: la escritura va por `sonda_escritura`.
- La caché de 5 s no se aplica a rutas locales; un enlace local hacia la red se resuelve con plazo y sin
  `os.access`; la poda de respaldos omite las raíces de red sin listarlas; `_huella_destino` y
  `_uuid_del_volumen` usan las sondas acotadas en red.
- El vigilante y los LaunchAgents usan los ayudantes acotados y conservan las entradas parciales; un listado lento
  devuelve lo leído con estado LENTO; `verificar_volumen` usa `stat_acotado` para la raíz.

Nada de `/Volumes` real: la trampa del subproceso falla con AssertionError si se toca, y el HOME, `BRIDA_TMP`,
`GESTOR_PRUEBA` y el montaje simulado viven en el sandbox de la prueba.
"""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
BIN = (Path(LIB).parent / "bin") if (Path(LIB).parent / "bin").is_dir() else (Path(LIB) / "bin")
CATALOGO = BIN / "mcode-catalogo"
sys.path.insert(0, LIB)
from gestor_modelos import almacenamiento, almacenamiento_config as ac, reparar_rutas as rr, rutas  # noqa: E402

SITECUSTOMIZE = r'''
# sitecustomize temporal de test_red_access_01: se escribe en el sandbox y se borra con él.
import importlib
import os
import sys
import time
import types

_LIB = os.environ.get("RED_ACCESS_LIB")
_SMB = os.environ.get("RED_ACCESS_SMB")
_MARCA = os.environ.get("RED_ACCESS_MARCA")
_BLOQUEO = float(os.environ.get("RED_ACCESS_BLOQUEO", "20"))
_OPEN = os.open
_ACCESS = os.access


def _texto(ruta):
    if isinstance(ruta, (str, bytes, os.PathLike)):
        try:
            return os.fsdecode(os.fspath(ruta))
        except (TypeError, ValueError):
            return None
    return None


def _en_volumes_real(ruta):
    texto = _texto(ruta)
    return bool(texto) and (texto == "/Volumes" or texto.startswith("/Volumes/"))


def _marcar(motivo):
    if not _MARCA:
        return
    try:
        fd = _OPEN(_MARCA, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        os.write(fd, (motivo + "\n").encode("utf-8"))
        os.close(fd)
    except OSError:
        pass


def _access(ruta, modo, *args, **kwargs):
    texto = _texto(ruta)
    if texto and (_en_volumes_real(ruta) or (_SMB and (texto == _SMB or texto.startswith(_SMB + "/")))):
        _marcar("ACCESS_BLOQUEADO " + texto)
        time.sleep(_BLOQUEO)
    return _ACCESS(ruta, modo, *args, **kwargs)


def _envolver(nombre):
    real = getattr(os, nombre)

    def envuelta(*args, **kwargs):
        ruta = args[0] if args else kwargs.get("path", kwargs.get("name"))
        if _en_volumes_real(ruta):
            raise AssertionError("toque prohibido a /Volumes real desde os.%s: %r" % (nombre, ruta))
        return real(*args, **kwargs)

    envuelta.__name__ = nombre
    setattr(os, nombre, envuelta)


# Además de las lecturas, se envuelven os.open, os.unlink y os.mkdir.
for _nombre in ("stat", "lstat", "scandir", "listdir", "statvfs", "open", "unlink", "mkdir"):
    _envolver(_nombre)
os.access = _access

_ESCRITURA_EVENTOS = ("os.remove", "os.unlink", "os.mkdir", "os.rmdir", "os.rename", "os.replace",
                      "os.chmod", "os.chown", "os.truncate", "os.symlink", "os.link")


def _auditar(evento, args):
    if evento == "open":
        valores = (list(args) + [None, None, None])[:3]
        ruta, modo, flags = valores
        escribe = isinstance(modo, str) and any(c in modo for c in "wax+")
        if isinstance(flags, int) and (flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC | os.O_APPEND)):
            escribe = True
        if escribe and _en_volumes_real(ruta):
            raise AssertionError("escritura prohibida en /Volumes real: %r" % (ruta,))
    elif evento in _ESCRITURA_EVENTOS:
        for valor in args[:2]:
            if _en_volumes_real(valor):
                raise AssertionError("escritura prohibida en /Volumes real (%s): %r" % (evento, valor))


sys.addaudithook(_auditar)

# Montaje SMB simulado antes de importar cualquier módulo del producto: el paquete se registra sin su __init__
# para instalar la tabla de montajes primero (mismo patrón que test_sondas_acotadas).
if _LIB:
    _paquete = types.ModuleType("gestor_modelos")
    _paquete.__path__ = [os.path.join(_LIB, "gestor_modelos")]
    sys.modules["gestor_modelos"] = _paquete
    _ac = importlib.import_module("gestor_modelos.almacenamiento_config")
    if _SMB:
        _ac.montajes = lambda: [
            {"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
            {"punto": _SMB, "tipo": "smbfs", "origen": "//u@192.0.2.10/BibliotecaCompartida"},
        ]
        _ac._GETFSSTAT = object()
        _ac._responde = lambda *a, **k: True
'''


def _entorno(base: str, **extra) -> dict:
    entorno = {
        "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": os.path.join(base, "home"),
        "TMPDIR": os.path.join(base, "tmp"),
        "BRIDA_TMP": os.path.join(base, "brida-tmp"),
        "BRIDA_CONFIG_DIR": os.path.join(base, "config"),
        "BRIDA_ALMACENAMIENTO_CONFIG": os.path.join(base, "almacenamiento.json"),
        "GESTOR_PRUEBA": os.path.join(base, "brida-tmp", "pruebas-gestor"),
        "PYTHONDONTWRITEBYTECODE": "1",
    }
    entorno.update(extra)
    return entorno


class _MontajeRed(unittest.TestCase):
    """Sandbox con un montaje SMB simulado (carpeta local en la tabla de montajes) para cada prueba."""

    def setUp(self):
        raiz = rutas.PRUEBA or None
        self.base = os.path.realpath(tempfile.mkdtemp(prefix="red-access-", dir=raiz))
        self.addCleanup(shutil.rmtree, self.base, True)
        self.smb = os.path.join(self.base, "BibliotecaCompartida")
        os.makedirs(self.smb, exist_ok=True)
        self.tabla = [
            {"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
            {"punto": self.smb, "tipo": "smbfs", "origen": "//u@192.0.2.10/BibliotecaCompartida"},
        ]
        ac._CACHE_SONDEO.clear()
        for parche in (mock.patch.object(ac, "montajes", return_value=self.tabla),
                       mock.patch.object(ac, "_GETFSSTAT", object()),
                       mock.patch.object(ac, "_responde", return_value=True)):
            parche.start()
            self.addCleanup(parche.stop)
        self.addCleanup(ac._vaciar_cache)
        self.addCleanup(ac._CACHE_SONDEO.clear)
        self.addCleanup(self._soltar)
        self._soltar()

    def _soltar(self):
        limite = time.monotonic() + 30
        while rutas._EN_VUELO and time.monotonic() < limite:
            time.sleep(0.01)
        for cache in (rutas._SONDAS, rutas._BARRIDAS, rutas._EN_VUELO, rutas._VUELO_POR_MONTAJE):
            cache.clear()


class TestTrampaAccess(_MontajeRed):
    """El montaje simulado cuelga `os.access`; importar y escanear no pueden tocarlo."""

    def _preparar_sitio(self, *, bloqueo="20"):
        sitio = os.path.join(self.base, "site")
        os.makedirs(sitio, exist_ok=True)
        with open(os.path.join(sitio, "sitecustomize.py"), "w", encoding="utf-8") as fh:
            fh.write(SITECUSTOMIZE)
        for sub in ("home", "tmp", "brida-tmp/pruebas-gestor", "config",
                    "home-catalogo/.local", "home-catalogo/.config/brida"):
            os.makedirs(os.path.join(self.base, sub), exist_ok=True)
        gguf = os.path.join(self.smb, "gguf_prueba")
        b = os.path.join(gguf, "b")
        os.makedirs(b, exist_ok=True)
        os.makedirs(os.path.join(gguf, "a"), exist_ok=True)
        with open(os.path.join(b, "x.gguf"), "wb") as fh:
            fh.write(b"GGUF" + b"\0" * 64)
        ilegible = os.path.join(gguf, "a")
        os.chmod(ilegible, 0o000)
        self.addCleanup(os.chmod, ilegible, 0o755)
        marca = os.path.join(self.base, "marca-access.txt")
        with open(os.path.join(self.base, "almacenamiento.json"), "w", encoding="utf-8") as fh:
            json.dump({"version": 1}, fh)
        cat_home = os.path.join(self.base, "home-catalogo")
        os.symlink(LIB, os.path.join(cat_home, ".local", "lib"))
        biblioteca = os.path.join(self.smb, "AI")
        os.makedirs(os.path.join(biblioteca, "models"), exist_ok=True)
        with open(os.path.join(cat_home, ".config", "brida", "raices.json"), "w", encoding="utf-8") as fh:
            json.dump({"nvme": biblioteca}, fh)
        entorno = _entorno(self.base, PYTHONPATH=sitio, RED_ACCESS_LIB=LIB, RED_ACCESS_SMB=self.smb,
                           RED_ACCESS_GGUF=gguf, RED_ACCESS_MARCA=marca, RED_ACCESS_BLOQUEO=str(bloqueo))
        return sitio, gguf, marca, entorno

    def test_importaciones_y_catalogo_no_llaman_access_remoto(self):
        sitio, gguf, marca, entorno = self._preparar_sitio(bloqueo="20")
        script = (
            "import json, os, time\n"
            "t0 = time.monotonic()\n"
            "from gestor_modelos import rutas, gguf_locales\n"
            "t_import = time.monotonic() - t0\n"
            "res = gguf_locales.explorar(raices=[('prueba', os.environ['RED_ACCESS_GGUF'])], limite=100)\n"
            "print(json.dumps({'t_import': t_import, 't_total': time.monotonic() - t0,\n"
            "                  'modelos': [m['ruta'] for m in res['modelos']], 'avisos': res['avisos'],\n"
            "                  'estado': res['estado']}))\n"
        )
        inicio = time.monotonic()
        proceso = subprocess.run([sys.executable, "-B", "-c", script], cwd=self.base, env=entorno,
                                 capture_output=True, text=True, timeout=15)
        duracion = time.monotonic() - inicio
        self.assertEqual(proceso.returncode, 0, proceso.stderr[-3000:])
        salida = json.loads(proceso.stdout.strip().splitlines()[-1])
        self.assertLess(duracion, 10.0)
        self.assertLess(salida["t_total"], 10.0)
        self.assertEqual(salida["estado"], "ok")
        self.assertIn(os.path.join(gguf, "b", "x.gguf"), salida["modelos"])
        # El directorio `a/` ilegible se salta con aviso y no vacía el resto del escaneo.
        self.assertTrue(any("no se pudo leer" in aviso and os.path.join(gguf, "a") in aviso
                            for aviso in salida["avisos"]), salida["avisos"])
        self.assertFalse(os.path.exists(marca), "importar o escanear llamó a os.access en red")

        cat_home = os.path.join(self.base, "home-catalogo")
        entorno_cat = dict(entorno)
        entorno_cat.pop("GESTOR_PRUEBA", None)
        entorno_cat["HOME"] = cat_home
        entorno_cat["BRIDA_CONFIG_DIR"] = os.path.join(cat_home, ".config", "brida")
        inicio = time.monotonic()
        proceso = subprocess.run([sys.executable, "-B", str(CATALOGO), "--ver"], cwd=self.base, env=entorno_cat,
                                 capture_output=True, text=True, timeout=15)
        duracion = time.monotonic() - inicio
        self.assertEqual(proceso.returncode, 0, proceso.stderr[-3000:])
        self.assertLess(duracion, 10.0)
        self.assertFalse(os.path.exists(marca), "mcode-catalogo --ver llamó a os.access en red")

    def test_mutacion_access_remoto_se_detecta(self):
        sitio, gguf, marca, entorno = self._preparar_sitio(bloqueo="0.3")
        script = (
            "import json, os\n"
            "from gestor_modelos import gguf_locales, rutas\n"
            "def con_access(ruta):\n"
            "    return rutas.SI if os.access(ruta, os.R_OK) else rutas.NO\n"
            "gguf_locales.rutas.sonda_lectura_archivo = con_access\n"
            "res = gguf_locales.explorar(raices=[('prueba', os.environ['RED_ACCESS_GGUF'])], limite=100)\n"
            "print(json.dumps({'modelos': [m['ruta'] for m in res['modelos']]}))\n"
        )
        inicio = time.monotonic()
        proceso = subprocess.run([sys.executable, "-B", "-c", script], cwd=self.base, env=entorno,
                                 capture_output=True, text=True, timeout=15)
        duracion = time.monotonic() - inicio
        self.assertEqual(proceso.returncode, 0, proceso.stderr[-3000:])
        salida = json.loads(proceso.stdout.strip().splitlines()[-1])
        self.assertGreaterEqual(duracion, 0.2)
        self.assertTrue(os.path.isfile(marca), "la trampa de os.access no saltó con access en red")
        self.assertIn("ACCESS_BLOQUEADO", Path(marca).read_text(encoding="utf-8"))
        self.assertIn(os.path.join(gguf, "b", "x.gguf"), salida["modelos"])


class TestOllamaSinManifests(_MontajeRed):
    def test_ollama_sin_manifests_no_propone_limpieza(self):
        ollama = os.path.join(self.base, "ollama")
        blobs = os.path.join(ollama, "blobs")
        os.makedirs(blobs)
        archivos = {}
        for nombre in ("sha256-aaa", "sha256-bbb"):
            ruta = os.path.join(blobs, nombre)
            with open(ruta, "wb") as fh:
                fh.write(b"x" * 128)
            archivos[ruta] = (128, None)
        avisos: list[str] = []
        with mock.patch.object(almacenamiento, "OLLAMA", ollama):
            modelos, limpieza = almacenamiento._ollama(archivos, [], avisos)
        self.assertEqual(modelos, [])
        self.assertEqual(limpieza, [])


class TestPermisoRuta(_MontajeRed):
    def test_ocho_hilos_por_ciento_cincuenta_rondas_no_dan_falso_lento_local(self):
        resultados: list[str] = []
        errores: list[BaseException] = []
        salida = threading.Barrier(8)

        def trabajar():
            try:
                salida.wait(5)
                locales = []
                for _ in range(150):
                    locales.append(rutas.permiso_ruta("/bin/ls", os.X_OK, archivo=True))
                resultados.extend(locales)
            except BaseException as error:   # noqa: BLE001 — se informa al hilo principal
                errores.append(error)

        with mock.patch.object(rutas, "realpath_acotado",
                               side_effect=AssertionError("realpath_acotado no debe resolver rutas locales")):
            hilos = [threading.Thread(target=trabajar) for _ in range(8)]
            for hilo in hilos:
                hilo.start()
            for hilo in hilos:
                hilo.join(30)
        self.assertEqual(errores, [])
        self.assertEqual(len(resultados), 1200)
        self.assertEqual([r for r in resultados if r != rutas.SI], [])

    def test_permiso_ruta_rechaza_mode_000_en_un_montaje_remoto(self):
        protegido = os.path.join(self.smb, "protegido.txt")
        with open(protegido, "w", encoding="utf-8") as fh:
            fh.write("datos")
        os.chmod(protegido, 0o000)
        self.addCleanup(os.chmod, protegido, 0o600)
        publico = os.path.join(self.smb, "publico.txt")
        with open(publico, "w", encoding="utf-8") as fh:
            fh.write("datos")
        os.chmod(publico, 0o644)
        avisos: list[str] = []
        self.assertEqual(rutas.permiso_ruta(publico, os.R_OK, archivo=True), rutas.SI)
        self.assertEqual(rutas.permiso_ruta(protegido, os.R_OK, archivo=True, avisos=avisos), rutas.NO)
        self.assertTrue(any("sin permiso de lectura" in aviso for aviso in avisos), avisos)
        self.assertEqual(rutas.permiso_ruta(protegido, os.X_OK, archivo=True), rutas.NO)

    def test_escritura_se_comprueba_con_sonda_y_no_con_permiso_ruta(self):
        carpeta = os.path.join(self.base, "carpeta-escritura")
        os.makedirs(carpeta)
        for permiso in (os.W_OK, os.R_OK | os.W_OK):
            with self.assertRaises(ValueError) as contexto:
                rutas.permiso_ruta(carpeta, permiso)
            self.assertIn("sonda_escritura", str(contexto.exception))
        self.assertEqual(rutas.sonda_escritura(carpeta), rutas.SI)

    def test_sondas_locales_reflejan_cambios_sin_esperar_el_ttl(self):
        carpeta = os.path.join(self.base, "local")
        os.makedirs(carpeta)
        archivo = os.path.join(carpeta, "dato.txt")
        with open(archivo, "w", encoding="utf-8") as fh:
            fh.write("v1")
        self.assertEqual(rutas.stat_acotado(archivo)[0], rutas.SI)
        self.assertEqual(rutas.es_directorio_acotado(carpeta), rutas.SI)
        os.unlink(archivo)
        self.assertEqual(rutas.stat_acotado(archivo), (rutas.NO, None))
        with open(archivo, "w", encoding="utf-8") as fh:
            fh.write("v2")
        self.assertEqual(rutas.stat_acotado(archivo)[0], rutas.SI)
        destino1 = os.path.join(carpeta, "destino1")
        destino2 = os.path.join(carpeta, "destino2")
        os.makedirs(destino1)
        os.makedirs(destino2)
        enlace = os.path.join(self.base, "enlace-local")
        os.symlink(destino1, enlace)
        self.assertEqual(rutas.realpath_acotado(enlace), os.path.realpath(destino1))
        os.unlink(enlace)
        os.symlink(destino2, enlace)
        self.assertEqual(rutas.realpath_acotado(enlace), os.path.realpath(destino2))

    def test_permiso_de_enlace_local_hacia_red_resuelve_con_plazo(self):
        dato = os.path.join(self.smb, "dato.txt")
        with open(dato, "w", encoding="utf-8") as fh:
            fh.write("contenido")
        os.chmod(dato, 0o644)
        enlace = os.path.join(self.base, "enlace-a-red")
        os.symlink(dato, enlace)
        with mock.patch.object(os, "access",
                               side_effect=AssertionError("os.access sobre un enlace local hacia la red")):
            inicio = time.monotonic()
            self.assertEqual(rutas.permiso_ruta(enlace, os.R_OK, archivo=True), rutas.SI)
            self.assertLess(time.monotonic() - inicio, rutas.PLAZO_SONDA_S + 0.8)


class TestListadosAcotados(_MontajeRed):
    def test_listado_lento_devuelve_entradas_parciales(self):
        carpeta = os.path.join(self.base, "muchas")
        os.makedirs(carpeta)
        for numero in range(600):
            with open(os.path.join(carpeta, f"f{numero:04d}"), "w", encoding="utf-8"):
                pass
        lstat_real = os.lstat

        def lenta(ruta, *args, **kwargs):
            time.sleep(0.003)
            return lstat_real(ruta, *args, **kwargs)

        avisos: list[str] = []
        with mock.patch.object(os, "lstat", side_effect=lenta):
            inicio = time.monotonic()
            entradas, estado = rutas.scandir_entradas_acotado(carpeta, plazo=0.2, avisos=avisos)
            duracion = time.monotonic() - inicio
        self.assertEqual(estado, rutas.LENTO)
        self.assertGreater(len(entradas), 0)
        self.assertLess(len(entradas), 600)
        self.assertTrue(all(clase == "f" for _nombre, clase in entradas))
        self.assertTrue(any("no respondió dentro del plazo" in aviso and carpeta in aviso for aviso in avisos), avisos)
        self.assertLess(duracion, 1.0)

    def test_launchagents_configurable_usa_listado_acotado_y_conserva_parcial(self):
        directorio = os.path.join(self.base, "LaunchAgents")
        os.makedirs(directorio)
        prefijo = rr._AGENTES_GESTIONADOS[0]
        nombre = f"{prefijo}prueba.plist"
        with open(os.path.join(directorio, nombre), "wb") as fh:
            plistlib.dump({"Label": f"{prefijo}prueba", "WatchPaths": ["/ruta/uno", "/ruta/dos"]}, fh)
        escandir_real = rutas.scandir_nombres_acotado
        consultadas: list[str] = []

        def escandir(carpeta, *args, **kwargs):
            consultadas.append(str(carpeta))
            if os.path.abspath(str(carpeta)) == directorio:
                return [nombre], rutas.LENTO
            return escandir_real(carpeta, *args, **kwargs)

        with mock.patch.object(os, "listdir", side_effect=AssertionError("listado sin plazo sobre LaunchAgents")), \
                mock.patch.object(rr.rutas, "scandir_nombres_acotado", side_effect=escandir):
            salida = rr._rutas_launchagents(directorio)
        self.assertEqual(consultadas, [directorio])
        self.assertEqual([item["ruta"] for item in salida], ["/ruta/uno", "/ruta/dos"])
        self.assertEqual({item["campo"] for item in salida}, {"WatchPaths"})

    def test_poda_omite_raices_de_red_sin_listarlas(self):
        red = os.path.join(self.smb, "respaldos")
        os.makedirs(red, exist_ok=True)
        with mock.patch.object(rutas, "scandir_nombres_acotado",
                               side_effect=AssertionError("listó una raíz de red")), \
                mock.patch.object(os, "listdir", side_effect=AssertionError("listó una raíz de red")):
            rr._podar_respaldos(red)
        local = os.path.join(self.base, "respaldos-locales")
        os.makedirs(local)
        viejo = os.path.join(local, "viejo.antes-reparar-rutas")
        reciente = os.path.join(local, "reciente.antes-reparar-rutas")
        for ruta in (viejo, reciente):
            with open(ruta, "w", encoding="utf-8"):
                pass
        ahora = time.time()
        hace = ahora - (rr.RETENCION_RESPALDOS_D + 1) * 86400
        os.utime(viejo, (hace, hace))
        rr._podar_respaldos(local, ahora=ahora)
        self.assertFalse(os.path.exists(viejo))
        self.assertTrue(os.path.exists(reciente))


class TestAlmacenamientoConfig(_MontajeRed):
    def test_almacenamiento_config_usa_stat_acotado_para_la_raiz(self):
        volumen = os.path.join(self.base, "volumen")
        os.makedirs(volumen)
        punto = self.base
        stat_real = rutas.stat_acotado
        llamadas: list[str] = []

        def espia(ruta, *args, **kwargs):
            llamadas.append(os.path.abspath(str(ruta)))
            return stat_real(ruta, *args, **kwargs)

        def es_montaje(propia):
            return os.path.abspath(str(propia)) == punto

        with mock.patch.object(ac, "ruta_accesible", return_value=True), \
                mock.patch.object(ac, "realpath_seguro", return_value=volumen), \
                mock.patch.object(ac.Path, "is_mount", new=es_montaje), \
                mock.patch.object(rutas, "stat_acotado", side_effect=espia):
            salida = ac.verificar_volumen({"ruta": volumen, "uuid": "AAAA"}, config={})
        self.assertIn(volumen, llamadas)
        self.assertIn(punto, llamadas)
        self.assertIn("/", llamadas)
        self.assertIn("estado", salida)

    def test_uuid_de_volumen_usa_sondas_con_plazo_en_red(self):
        carpeta = os.path.join(self.smb, "volumen")
        os.makedirs(carpeta, exist_ok=True)
        stat_real = rutas.stat_acotado
        realpath_real = rutas.realpath_acotado
        llamadas_stat: list[str] = []
        llamadas_real: list[str] = []
        directas: list[tuple[str, str]] = []

        def stat_espia(ruta, *args, **kwargs):
            llamadas_stat.append(os.path.abspath(str(ruta)))
            return stat_real(ruta, *args, **kwargs)

        def realpath_espia(ruta, *args, **kwargs):
            llamadas_real.append(os.path.abspath(str(ruta)))
            return realpath_real(ruta, *args, **kwargs)

        os_stat_real = os.stat

        def stat_os(ruta, *args, **kwargs):
            if isinstance(ruta, (str, bytes, os.PathLike)):
                texto = os.fsdecode(os.fspath(ruta))
                if texto.startswith(self.smb):
                    directas.append((texto, threading.current_thread().name))
            return os_stat_real(ruta, *args, **kwargs)

        ac._CACHE_IDENTIFICADOR.clear()
        with mock.patch.object(rutas, "stat_acotado", side_effect=stat_espia), \
                mock.patch.object(rutas, "realpath_acotado", side_effect=realpath_espia), \
                mock.patch.object(os, "stat", side_effect=stat_os), \
                mock.patch.object(ac, "_leer_statfs", return_value=None), \
                mock.patch.object(ac, "_uuid_nativo_del_volumen", return_value="UUID-PRUEBA"):
            resultado = ac._uuid_del_volumen(Path(carpeta))
        self.assertEqual(resultado, "UUID-PRUEBA")
        self.assertIn(carpeta, llamadas_stat)
        self.assertTrue(llamadas_real)
        self.assertEqual([d for d in directas if d[1] == "MainThread"], [])


class TestVigilanteRed(_MontajeRed):
    def _cargar_vigilante(self):
        pruebas = os.environ.get("GESTOR_PRUEBA")
        if not pruebas or not os.path.isdir(pruebas):
            self.fail("la prueba exige un GESTOR_PRUEBA existente")
        home = os.path.join(self.base, "home-vigilante")
        os.makedirs(home, exist_ok=True)
        previo = os.environ.get("HOME")
        os.environ["HOME"] = home
        try:
            nombre = "modelos_vigilante_red_access_01"
            cargador = SourceFileLoader(nombre, os.path.join(LIB, "bin", "modelos-vigilante"))
            spec = importlib.util.spec_from_loader(nombre, cargador)
            modulo = importlib.util.module_from_spec(spec)
            cargador.exec_module(modulo)
        finally:
            if previo is None:
                os.environ.pop("HOME", None)
            else:
                os.environ["HOME"] = previo
        return modulo

    def test_modelos_vigilante_omite_raiz_lenta_con_motivo(self):
        vg = self._cargar_vigilante()
        raiz = os.path.join(self.base, "runtimes", "mlak")
        os.makedirs(raiz)
        entradas_real = rutas.scandir_entradas_acotado

        def lenta(carpeta, *args, **kwargs):
            if os.path.abspath(str(carpeta)) == raiz:
                return [("0.5.0", "d")], rutas.LENTO
            return entradas_real(carpeta, *args, **kwargs)

        with mock.patch.object(rutas, "scandir_entradas_acotado", side_effect=lenta), \
                mock.patch.object(vg, "log") as registro:
            self.assertEqual(vg._versiones_instaladas(raiz, ""), [])
        self.assertTrue(any("no respondió dentro del plazo" in str(args) and "se omite la raíz" in str(args)
                            for args, _kwargs in registro.call_args_list), registro.call_args_list)
        raiz_ok = os.path.join(self.base, "runtimes", "ok")
        os.makedirs(os.path.join(raiz_ok, "0.5.0"))
        with open(os.path.join(raiz_ok, "0.5.0", "bin"), "w", encoding="utf-8") as fh:
            fh.write("x")
        self.assertEqual(vg._versiones_instaladas(raiz_ok, ""), ["0.5.0"])


if __name__ == "__main__":
    unittest.main()
