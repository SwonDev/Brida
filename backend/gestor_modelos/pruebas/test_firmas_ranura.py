"""Firmas de una ranura de pruebas. Una firma de ranura se acepta solo si TODOS los datos efectivos del backend (la config
y cada ruta absoluta de `rutas`, tras realpath) están dentro de UNA misma `ranuras/<1-12>/`. Si cualquier dato es real,
o hay dos ranuras, o la ranura no es válida, se rechaza (fallo cerrado). Ninguna variable de entorno interviene: una
variable puesta a mano y `BRIDA_CONFIG_DIR` (`BRIDA_CONFIG_DIR` a una ranura con raíces reales) tienen que dar rechazo."""
from __future__ import annotations

import contextlib
import io
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import firmas_almacen, firmas_ranuras, firmas_verificacion, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas.test_firmas import Clave  # noqa: E402

# Aislamiento: otra prueba de la suite deja `subprocess.run` parcheado sin deshacer; las claves de esta prueba usan openssl.
# Se restaura el original capturado al cargar el módulo (antes de ejecutar ningún test).
_SUBPROCESO_RUN_ORIGINAL = subprocess.run


def setUpModule():
    subprocess.run = _SUBPROCESO_RUN_ORIGINAL

# Driver de la PoC por la vía real: `rutas` se importa con su `BRIDA_CONFIG_DIR` real y `app_api.despachar` atiende la
# orden. Solo se sustituye la constante `RAIZ_RANURAS` por una temporal: la prueba no escribe en builds/ranuras.
DRIVER_POC = r"""
import io, json, sys
from gestor_modelos import app_api, firmas, firmas_ranuras
entrada = json.load(sys.stdin)
firmas_ranuras.RAIZ_RANURAS = entrada["ranuras"]
salida = {}
try:
    salida["raiz"] = firmas.raiz_ranura()
except ValueError as error:
    salida["raiz"] = "ValueError: " + str(error)
salida["alta"] = app_api.despachar(["firma", "ranura", "registrar", "--json-stdin"],
                                   stdin=io.StringIO(json.dumps(entrada["alta"])))
salida["verificar"] = firmas.verificar({"firma": entrada["firma"]}, accion="benchmark.ejecutar", huella="sha256:h")
print(json.dumps(salida, default=str))
"""


class _PopenFalso:
    """Hijo falso para comprobar plazos y colección sin abrir volumenes reales."""

    def __init__(self, *, primera=None, siempre_timeout=False):
        self.primera = primera
        self.siempre_timeout = siempre_timeout
        self.wait_calls = []
        self.kill_calls = 0
        self.returncode = None

    def wait(self, timeout=None):
        self.wait_calls.append(timeout)
        if len(self.wait_calls) == 1 and self.primera is not None:
            raise self.primera
        if self.siempre_timeout:
            raise subprocess.TimeoutExpired("sonda", timeout or 0)
        self.returncode = 0
        return 0

    def kill(self):
        self.kill_calls += 1

    def poll(self):
        return self.returncode


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_firmas_ranura", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-ranura-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFirmasRanura(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import firmas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.f = firmas
        self.tmp = tempfile.mkdtemp(prefix="ranura-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.tmp, True)
        # Raíz de ranuras de la prueba: sustituye a la de la biblioteca. Así nada escribe fuera del sandbox.
        self.ranuras = os.path.join(self.tmp, "ranuras")
        self.enter_context(mock.patch.object(firmas_ranuras, "RAIZ_RANURAS", self.ranuras))
        # La config real de la prueba (PRUEBA por defecto) NO cae bajo ranuras/: todas sus rutas están en el sandbox.
        self.principal = Clave(self.tmp)
        self.clave2 = Clave(self.tmp)
        self.atacante = Clave(self.tmp)
        self.almacen2 = self._almacen(2)
        self.almacen3 = self._almacen(3)
        self.almacen9 = self._almacen(9)

    def enter_context(self, cm):
        valor = cm.__enter__()
        self.addCleanup(cm.__exit__, None, None, None)
        return valor

    def _almacen(self, n: int) -> str:
        ruta = os.path.join(self.ranuras, str(n), "almacen")
        os.makedirs(ruta)
        return ruta

    def _datos_bajo(self, carpeta: str) -> None:
        """Todas las rutas de datos efectivas de `rutas` (y la config) dentro de `carpeta`: es lo que cumple una ranura."""
        for nombre in self.f._rutas_datos():
            ruta = os.path.join(carpeta, nombre.lower())
            os.makedirs(ruta, exist_ok=True)   # rutas.asegurar_firmas abre la carpeta de firmas: tiene que existir
            self.enter_context(mock.patch.object(rutas, nombre, ruta))

    def _ranura_completa(self, n: int) -> str:
        """Todos los datos en la ranura n. Devuelve su almacén."""
        carpeta = os.path.join(self.ranuras, str(n))
        self._datos_bajo(carpeta)
        return os.path.join(carpeta, "almacen")

    def _parcial(self, nombre: str, ruta: str) -> None:
        """Una sola raíz en `ruta` (el resto, como están). Sirve para simular una raíz real o mal puesta."""
        self.enter_context(mock.patch.object(rutas, nombre, ruta))

    def firma(self, clave, accion, huella, *, nonce=None, dominio=None):
        """Sin `dominio`: formato v1 (solo vale por la vía real). Con `dominio` («real» o «ranura:<n>»): formato v2, que
        firma el dominio."""
        fecha = self.f.datetime.datetime.now(self.f.datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = nonce or secrets.token_urlsafe(18)
        if dominio is None:
            valor = clave.firmar(self.f.mensaje((accion, huella), fecha, nonce))
            return {"algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": nonce, "valor": valor}
        texto = "\n".join(("brida-confirmacion:v2", dominio, accion, huella, fecha, nonce))
        valor = clave.firmar(texto.encode("utf-8"))
        return {"algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": nonce, "valor": valor, "dominio": dominio}

    def _registro_escrito_a_mano(self, almacen: str, clave: Clave) -> None:
        """Simula un alta sin pasar por el backend: el atacante deja su clave en el registro de la ranura."""
        ruta = os.path.join(almacen, self.f.REGISTRO_RANURA)
        datos = {"version_registro": 1, "claves": [{"clave_publica": clave.publica, "huella_clave": "sha256:a",
                                                   "estado": "activa", "registrada_el": "2026-12-03 00:00:00"}]}
        with open(ruta, "w", encoding="utf-8") as archivo:
            json.dump(datos, archivo)
        os.chmod(ruta, 0o600)

    def _alta(self, clave: Clave) -> dict:
        return self.f.registrar_ranura({"version_contrato": 1, "clave_publica": clave.publica})

    def test_la_comprobacion_de_volumen_abre_un_directorio(self):
        """La comprobación con plazo abre la carpeta en un subproceso; una que no vuelve (volumen
        bloqueado) se rechaza, y una carpeta que no existe no es un bloqueo (pasa)."""
        self.assertTrue(firmas_almacen._volumen_abre(self.tmp))
        self.assertFalse(firmas_almacen._volumen_abre(self.tmp, plazo=0.1,
                                              abrir=lambda r, p: __import__("time").sleep(1)))
        self.assertTrue(firmas_almacen._volumen_abre(os.path.join(self.tmp, "no-existe"), plazo=1.0))

    def test_kill_con_espera_acotada_en_las_dos_ramas(self):
        """Ni TimeoutExpired ni otro fallo de wait pueden dejar un wait sin plazo."""
        import time
        for primera in (subprocess.TimeoutExpired("sonda", 0.01), RuntimeError("fallo")):
            with self.subTest(tipo=type(primera).__name__):
                proc = _PopenFalso(primera=primera, siempre_timeout=True)
                with mock.patch.object(firmas_almacen, "_SONDAS_EN_CURSO", {}), \
                        mock.patch.object(firmas_almacen, "_SONDAS_PENDIENTES", []), \
                        mock.patch.object(firmas_almacen, "_VOLUMEN_BLOQUEADO", {}), \
                        mock.patch.object(self.f.subprocess, "Popen", return_value=proc):
                    inicio = time.monotonic()
                    self.assertFalse(firmas_almacen._abrir_en_subproceso(self.tmp, plazo=0.01))
                    self.assertLess(time.monotonic() - inicio, 1.0)
                self.assertEqual(proc.wait_calls, [0.01, 0.5])
                self.assertEqual(proc.kill_calls, 1)

    def test_dos_hilos_comparten_una_apertura_y_liberan_el_proceso(self):
        """Dos comprobaciones simultáneas de una raíz sana comparten un único hijo y no dejan estado ni candados."""
        import threading
        import time

        liberar = os.path.join(self.tmp, "liberar-hijo")
        codigo = (
            "import os, sys, time\n"
            "limite = time.monotonic() + 10\n"
            f"while not os.path.exists({liberar!r}):\n"
            "    if time.monotonic() > limite:\n"
            "        raise SystemExit(2)\n"
            "    time.sleep(0.005)\n"
            "os.close(os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY))\n"
        )
        popen_original = self.f.subprocess.Popen
        procesos = []
        hilos = []

        def lanzar(*args, **kwargs):
            proc = popen_original(*args, **kwargs)
            procesos.append(proc)
            return proc

        def limpiar():
            Path(liberar).touch(exist_ok=True)
            for proc in procesos:
                if proc.poll() is None:
                    with contextlib.suppress(OSError):
                        proc.kill()
            for hilo in hilos:
                hilo.join(timeout=1)
            for proc in procesos:
                with contextlib.suppress(subprocess.TimeoutExpired, OSError):
                    proc.wait(timeout=1)

        self.addCleanup(limpiar)
        barrera = threading.Barrier(3)
        resultados = [None, None]
        errores = [None, None]

        def comprobar(indice):
            try:
                barrera.wait()
                resultados[indice] = firmas_almacen._abrir_en_subproceso(self.tmp, plazo=5)
            except Exception as exc:
                errores[indice] = exc

        with mock.patch.object(firmas_almacen, "_SONDAS_EN_CURSO", {}), \
                mock.patch.object(firmas_almacen, "_SONDAS_PENDIENTES", []), \
                mock.patch.object(firmas_almacen, "_VOLUMEN_BLOQUEADO", {}), \
                mock.patch.object(firmas_almacen, "CODIGO_ABRIR", codigo), \
                mock.patch.object(self.f.subprocess, "Popen", side_effect=lanzar):
            hilos = [threading.Thread(target=comprobar, args=(i,)) for i in range(2)]
            for hilo in hilos:
                hilo.start()
            try:
                barrera.wait()
                limite = time.monotonic() + 5
                while time.monotonic() < limite:
                    with firmas_almacen._LOCK_SONDAS:
                        estado = firmas_almacen._SONDAS_EN_CURSO.get(self.tmp)
                        esperando = estado is not None and estado.espera == 1
                    if esperando or len(procesos) > 1:
                        break
                    if not any(hilo.is_alive() for hilo in hilos):
                        break
                    time.sleep(0.005)
            finally:
                Path(liberar).touch(exist_ok=True)
            for hilo in hilos:
                hilo.join(timeout=6)

            self.assertFalse(any(hilo.is_alive() for hilo in hilos), "un hilo quedó esperando la sonda")
            self.assertEqual(errores, [None, None])
            self.assertEqual(resultados, [True, True])
            self.assertEqual(len(procesos), 1, "la raíz sana se abrió más de una vez")
            self.assertEqual(procesos[0].returncode, 0, "el hijo de la sonda no se recogió correctamente")
            self.assertEqual(firmas_almacen._SONDAS_EN_CURSO, {})
            self.assertEqual(firmas_almacen._SONDAS_PENDIENTES, [])
            self.assertEqual(firmas_almacen._VOLUMEN_BLOQUEADO, {})
            self.assertTrue(firmas_almacen._LOCK_SONDAS.acquire(blocking=False), "quedó un candado de sondas tomado")
            firmas_almacen._LOCK_SONDAS.release()

    def test_error_de_popen_se_propaga_sin_publicar_exito(self):
        """Un OSError al lanzar el hijo no se convierte en éxito ni deja sonda o caché huérfana."""
        error = OSError("no se pudo lanzar la sonda")
        with mock.patch.object(firmas_almacen, "_SONDAS_EN_CURSO", {}), \
                mock.patch.object(firmas_almacen, "_SONDAS_PENDIENTES", []), \
                mock.patch.object(firmas_almacen, "_VOLUMEN_BLOQUEADO", {}), \
                mock.patch.object(self.f.subprocess, "Popen", side_effect=error) as lanzar:
            with self.assertRaises(OSError) as capturado:
                firmas_almacen._abrir_en_subproceso(self.tmp, plazo=0.01)
            self.assertIs(capturado.exception, error)
            self.assertEqual(lanzar.call_count, 1)
            self.assertEqual(firmas_almacen._SONDAS_EN_CURSO, {})
            self.assertEqual(firmas_almacen._SONDAS_PENDIENTES, [])
            self.assertEqual(firmas_almacen._VOLUMEN_BLOQUEADO, {})
            self.assertTrue(firmas_almacen._LOCK_SONDAS.acquire(blocking=False), "quedó un candado de sondas tomado")
            firmas_almacen._LOCK_SONDAS.release()

    def test_sonda_viva_bloquea_la_raiz_y_se_recoge_al_terminar(self):
        """La caché no permite otra sonda mientras el hijo vive; poll() lo recoge y se reanuda."""
        primero = _PopenFalso(siempre_timeout=True)
        segundo = _PopenFalso()
        with mock.patch.object(firmas_almacen, "_SONDAS_EN_CURSO", {}), \
                mock.patch.object(firmas_almacen, "_SONDAS_PENDIENTES", []), \
                mock.patch.object(firmas_almacen, "_VOLUMEN_BLOQUEADO", {}), \
                mock.patch.object(self.f.subprocess, "Popen", side_effect=[primero, segundo]) as lanzar:
            self.assertFalse(firmas_almacen._volumen_abre(self.tmp, plazo=0.01))
            self.assertEqual(lanzar.call_count, 1)
            firmas_almacen._VOLUMEN_BLOQUEADO[self.tmp] = 0
            self.assertFalse(firmas_almacen._volumen_abre(self.tmp, plazo=0.01))
            self.assertEqual(lanzar.call_count, 1, "no debe lanzarse otra sonda mientras el primero vive")
            primero.returncode = 0
            self.assertTrue(firmas_almacen._volumen_abre(self.tmp, plazo=0.01))
            self.assertEqual(lanzar.call_count, 2, "al recoger el hijo debe volver a sondearse")

    def test_una_apertura_que_no_vuelve_no_cuelga_la_verificacion(self):
        """Un volumen bloqueado no responde a `open()`. La acción responde con un error claro y accionable dentro del
        plazo en vez de colgarse para siempre (sin la comprobación con plazo, la prueba falla). La apertura
        sustituida es un hijo que no vuelve: el plazo lo mata y la verificación termina."""
        import time
        with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                mock.patch.object(firmas_almacen, "CODIGO_ABRIR", "import time; time.sleep(30)"):
            inicio = time.monotonic()
            error = self.f.verificar({"firma": {}}, accion="benchmark.ejecutar", huella="sha256:h")
        self.assertLess(time.monotonic() - inicio, firmas_almacen.PLAZO_VOLUMEN_S + 2.0)
        self.assertIsNotNone(error)
        self.assertIn("no responde", error["mensaje"])
        self.assertIn("disco está conectado", error["mensaje"])
        self.assertIn("macOS pide el permiso", error["mensaje"])

    def test_una_apertura_que_no_vuelve_rechaza_el_alta_sin_escribir(self):
        """El alta de la clave también se rechaza con el error accionable y no crea el registro."""
        import time
        antes = sorted(os.listdir(self.almacen3))
        with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                mock.patch.object(firmas_almacen, "CODIGO_ABRIR", "import time; time.sleep(30)"):
            inicio = time.monotonic()
            salida = self._alta(self.principal)
        self.assertLess(time.monotonic() - inicio, firmas_almacen.PLAZO_VOLUMEN_S + 2.0)
        self.assertEqual(salida["error"]["codigo"], "ranura")
        self.assertIn("no responde", salida["error"]["mensaje"])
        self.assertEqual(sorted(os.listdir(self.almacen3)), antes, "no se escribe nada en un volumen bloqueado")

    def test_un_volumen_que_se_bloquea_tras_fijar_se_rechaza_en_revalidar(self):
        """La ranura fijada se revalida con la misma comprobación con plazo antes de recorrer la raíz, cada dato y
        el almacén: revalidar() y verificacion() rechazan con el error accionable si el volumen deja de
        responder."""
        import time
        self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])

        def volumen(bloqueos: int):
            """Doble de `_volumen_abre`: la raíz de ranuras responde sus primeras `bloqueos - 1` comprobaciones y
            luego no; las carpetas de datos y el almacén responden siempre."""
            cuenta = {"raiz": 0}

            def abrir(ruta, plazo=None, **kwargs):
                if ruta == self.ranuras:
                    cuenta["raiz"] += 1
                    return cuenta["raiz"] < bloqueos
                return True

            return abrir

        # El volumen responde al fijar y deja de responder en la revalidación posterior: el plazo no se cuelga.
        firma = self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")
        with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                mock.patch.object(firmas_almacen, "_volumen_abre", side_effect=volumen(2)):
            with self.f.verificacion({"firma": firma}, accion="benchmark.ejecutar", huella="h") as v:
                self.assertIsNotNone(v.error, "la revalidación tras la firma debe rechazar el volumen bloqueado")
                self.assertEqual(v.error["codigo"], "firma")
                self.assertIn("no responde", v.error["mensaje"])
        # Y en el bloque ya verificado: fijar responde; revalidar() justo antes de escribir rechaza con el motivo.
        # Cada verificación consume su propio nonce: la firma es nueva.
        firma = self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")
        with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                mock.patch.object(firmas_almacen, "_volumen_abre", side_effect=volumen(3)):
            with self.f.verificacion({"firma": firma}, accion="benchmark.ejecutar", huella="h") as v:
                self.assertIsNone(v.error)
                inicio = time.monotonic()
                error = v.revalidar()
                self.assertLess(time.monotonic() - inicio, firmas_almacen.PLAZO_VOLUMEN_S + 2.0)
                self.assertEqual(error["codigo"], "firma")
                self.assertIn("no responde", error["mensaje"])
        # El alta de la clave detecta el bloqueo sobrevenido en su revalidación y no escribe el registro.
        ruta_registro = os.path.join(self.almacen3, self.f.REGISTRO_RANURA)
        antes = open(ruta_registro, encoding="utf-8").read()
        with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                mock.patch.object(firmas_almacen, "_volumen_abre", side_effect=volumen(2)):
            salida = self._alta(Clave(self.tmp))
        self.assertEqual(salida["error"]["codigo"], "ranura")
        self.assertIn("no responde", salida["error"]["mensaje"])
        self.assertEqual(open(ruta_registro, encoding="utf-8").read(), antes)

    def test_un_dato_o_el_almacen_bloqueado_se_rechaza_antes_de_recorrerlo(self):
        """La comprobación con plazo se hace antes de recorrer cada dato y el almacén, no solo la raíz: si uno deja
        de responder, fijar y revalidar rechazan con el error accionable."""
        self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])
        for bloqueado in (rutas.NVME, self.almacen3):
            with self.subTest(fijar=bloqueado):
                def abrir(ruta, plazo=None, **kwargs):
                    return ruta != bloqueado

                with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                        mock.patch.object(firmas_almacen, "_volumen_abre", side_effect=abrir):
                    with self.assertRaises(firmas_almacen.VolumenNoResponde):
                        self.f.raiz_ranura()
        for bloqueado in (rutas.NVME, self.almacen3):
            with self.subTest(bloqueado=bloqueado):
                def abrir(ruta, plazo=None, **kwargs):
                    return ruta != bloqueado

                with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                        mock.patch.object(firmas_almacen, "_volumen_abre", side_effect=abrir):
                    firma = self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")
                    with self.f.verificacion({"firma": firma}, accion="benchmark.ejecutar", huella="h") as v:
                        self.assertIsNotNone(v.error)
                        self.assertEqual(v.error["codigo"], "firma")
                        self.assertIn("no responde", v.error["mensaje"])
        for bloqueado in (rutas.NVME, self.almacen3):
            with self.subTest(revalidar=bloqueado):
                estado = {"bloqueado": None}

                def abrir(ruta, plazo=None, **kwargs):
                    return ruta != estado["bloqueado"]

                with mock.patch.object(firmas_almacen, "_volumen_externo", return_value=True), \
                        mock.patch.object(firmas_almacen, "_volumen_abre", side_effect=abrir):
                    firma = self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")
                    with self.f.verificacion({"firma": firma}, accion="benchmark.ejecutar", huella="h") as v:
                        self.assertIsNone(v.error)
                        estado["bloqueado"] = bloqueado
                        error = v.revalidar()
                        self.assertIsNotNone(error)
                        self.assertEqual(error["codigo"], "firma")
                        self.assertIn("no responde", error["mensaje"])

    # ── Rechazos por la vía real: la PoC ──────────────────────────────────────────────────────────
    def test_poc_r2_config_de_ranura_con_raices_reales_da_rechazo_por_la_via_real(self):
        """Un ataque como prueba. Un proceso que no es de pruebas (sin GESTOR_PRUEBA) fija BRIDA_CONFIG_DIR a una ranura
        con `estado` dentro de ella, y las demás raíces reales. Además deja la variable puesta a mano. Tiene que
        rechazar el alta de su clave y la firma, y no crear `firma-ranura.json`."""
        ranura9 = os.path.join(self.ranuras, "9")
        config = os.path.join(ranura9, "config")
        real = os.path.join(self.tmp, "real")
        for carpeta in (config, real, os.path.join(real, "hub"), os.path.join(real, "runtimes"),
                        os.path.join(real, "generaciones"), os.path.join(real, "nvme")):
            os.makedirs(carpeta, exist_ok=True)
        with open(os.path.join(config, "raices.json"), "w", encoding="utf-8") as archivo:
            json.dump({"nvme": os.path.join(real, "nvme"), "hf_hub": os.path.join(real, "hub"),
                       "runtimes": os.path.join(real, "runtimes"), "generaciones": os.path.join(real, "generaciones"),
                       "estado": os.path.join(ranura9, "estado")}, archivo)
        entrada = {"ranuras": self.ranuras,
                   "alta": {"version_contrato": 1, "clave_publica": self.atacante.publica},
                   "firma": self.firma(self.atacante, "benchmark.ejecutar", "sha256:h")}
        entorno = {k: v for k, v in os.environ.items()
                   if k not in ("GESTOR_PRUEBA", "GESTOR_TEST_INTERNO", "GESTOR_PRUEBA_RAIZ")}
        entorno.update({"HOME": os.path.join(self.tmp, "home"), "BRIDA_CONFIG_DIR": config,
                        "BRIDA_TMP": os.path.join(self.tmp, "tmp"), "BRIDA_FIRMA_RANURA": self.almacen9,
                        "PYTHONPATH": LIB, "PYTHONDONTWRITEBYTECODE": "1"})
        r = subprocess.run([sys.executable, "-c", DRIVER_POC], input=json.dumps(entrada), cwd=LIB,
                           capture_output=True, text=True, env=entorno, timeout=120)
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        salida = json.loads(r.stdout.strip().splitlines()[-1])
        self.assertTrue(salida["raiz"].startswith("ValueError"), salida["raiz"])
        self.assertEqual(salida["alta"]["error"]["codigo"], "ranura")
        self.assertEqual(salida["verificar"]["codigo"], "firma")
        self.assertIn("no es válida", salida["verificar"]["mensaje"])
        self.assertFalse(os.path.exists(os.path.join(self.almacen9, self.f.REGISTRO_RANURA)))

    def test_poc_r1_variable_puesta_a_mano_con_config_real_da_rechazo(self):
        """PoC: la config real y una clave del atacante escrita en el registro de la ranura 9. La firma se RECHAZA
        y `firma-ranura.json` nunca se lee: la variable de entorno no tiene efecto."""
        self.f.registrar({"version_contrato": 1, "clave_publica": self.principal.publica})
        self._registro_escrito_a_mano(self.almacen9, self.atacante)
        with mock.patch.dict(os.environ, {"BRIDA_FIRMA_RANURA": self.almacen9}), \
                mock.patch.object(firmas_ranuras, "_cargar_registro_ranura",
                                  wraps=firmas_ranuras._cargar_registro_ranura) as lectura:
            self.assertEqual(self._alta(self.atacante)["error"]["codigo"], "ranura")
            firma = self.firma(self.atacante, "benchmark.ejecutar", "sha256:h")
            error = self.f.verificar({"confirmado": True, "firma": firma}, accion="benchmark.ejecutar", huella="sha256:h")
            self.assertEqual(error["codigo"], "firma")
            self.assertIn("no corresponde", error["mensaje"])
            lectura.assert_not_called()

    def test_alta_con_config_real_se_rechaza_siempre(self):
        self.assertEqual(self._alta(self.clave2)["error"]["codigo"], "ranura")
        self.assertFalse(os.path.exists(os.path.join(self.almacen2, self.f.REGISTRO_RANURA)))

    def test_cli_app_api_alta_con_config_real_se_rechaza(self):
        from gestor_modelos import app_api
        salida = app_api.despachar(["firma", "ranura", "registrar", "--json-stdin"],
                                   stdin=io.StringIO(json.dumps({"version_contrato": 1,
                                                                 "clave_publica": self.clave2.publica})))
        self.assertEqual(salida["error"]["codigo"], "ranura")
        self.assertEqual(salida.get("version_contrato"), 1)

    def test_la_clave_de_ranura_solo_firma_su_accion_permitida(self):
        self._ranura_completa(2)
        self.assertIn("alta_ranura", self._alta(self.clave2))
        self.assertIsNone(self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h", dominio="ranura:2")},
                                           accion="benchmark.ejecutar", huella="h"))
        fuera = self.f.verificar({"firma": self.firma(self.clave2, "plan.ejecutar", "h", dominio="ranura:2")},
                                 accion="plan.ejecutar", huella="h")
        self.assertIn("fuera del alcance", fuera["mensaje"])

    def test_registro_v1_de_ranura_se_adapta_a_su_ambito(self):
        self._ranura_completa(2)
        self._registro_escrito_a_mano(self.almacen2, self.clave2)
        # El registro v1 se escribió a mano (sin alta): su ledger de nonces se crea vacío como en una ranura ya usada;
        # sin él, la barrera de ledger ausente rechazaría la primera firma.
        self.f._iniciar_nonces()
        self.assertIsNone(self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h", dominio="ranura:2")},
                                           accion="benchmark.ejecutar", huella="h"))
        self.assertIn("fuera del alcance", self.f.verificar(
            {"firma": self.firma(self.clave2, "plan.ejecutar", "h", dominio="ranura:2")},
            accion="plan.ejecutar", huella="h")["mensaje"])

    def test_firma_real_sigue_funcionando(self):
        self.f.registrar({"version_contrato": 1, "clave_publica": self.principal.publica})
        real = self.firma(self.principal, "benchmark.ejecutar", "sha256:h")
        self.assertIsNone(self.f.verificar({"confirmado": True, "firma": real},
                                           accion="benchmark.ejecutar", huella="sha256:h"))

    def test_config_efectiva_real_con_datos_en_ranura_falla_cerrado(self):
        """La config (BRIDA_CONFIG_DIR) cuenta como dato: una ranura con todos los datos y la config real no basta."""
        self._ranura_completa(2)
        self._parcial("CONFIG_DIR_RAICES", os.path.join(self.tmp, "config-real"))
        self.assertIn("no es válida", self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h")},
                                                       accion="benchmark.ejecutar", huella="h")["mensaje"])
        self.assertEqual(self._alta(self.clave2)["error"]["codigo"], "ranura")

    def test_un_solo_dato_real_con_el_resto_en_la_ranura_falla_cerrado(self):
        """Caso: `estado` en la ranura y el resto de raíces reales. Debe rechazar."""
        self._ranura_completa(2)
        self._parcial("NVME", os.path.join(self.tmp, "real", "nvme"))
        self.assertEqual(self._alta(self.clave2)["error"]["codigo"], "ranura")
        error = self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h")},
                                 accion="benchmark.ejecutar", huella="h")
        self.assertEqual(error["codigo"], "firma")
        self.assertIn("no es válida", error["mensaje"])

    def test_datos_en_dos_ranuras_fallan_cerrado(self):
        self._ranura_completa(2)
        self._parcial("NVME", os.path.join(self.ranuras, "3", "nvme"))
        self.assertIn("no es válida", self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h")},
                                                       accion="benchmark.ejecutar", huella="h")["mensaje"])

    def test_enlace_dentro_de_la_ranura_que_sale_de_ella_falla_cerrado(self):
        self._ranura_completa(2)
        real = os.path.join(self.tmp, "real-hub")
        os.makedirs(real)
        enlace = os.path.join(self.ranuras, "2", "hf_hub")
        shutil.rmtree(enlace)   # `_ranura_completa` creó la carpeta: se sustituye por un enlace que sale de la ranura
        os.symlink(real, enlace)
        self.assertEqual(self._alta(self.clave2)["error"]["codigo"], "ranura")
        self.assertIn("no es válida", self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h")},
                                                       accion="benchmark.ejecutar", huella="h")["mensaje"])

    def test_ruta_absoluta_nueva_de_rutas_cuenta_como_dato(self):
        """Por defecto toda ruta absoluta de `rutas` es dato: una nueva y real rechaza aunque el resto esté en la ranura."""
        self._ranura_completa(2)
        self.enter_context(mock.patch.object(rutas, "RUTA_NUEVA_DE_PRUEBA", os.path.join(self.tmp, "real", "nueva"),
                                             create=True))
        self.assertIn("no es válida", self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h")},
                                                       accion="benchmark.ejecutar", huella="h")["mensaje"])

    def test_raiz_de_ranura_no_valida_falla_cerrada(self):
        """Todos los datos en un directorio que no es una ranura válida: 0, 07, 13, «dos» o la raíz misma."""
        for carpeta in (os.path.join(self.ranuras, "13"), os.path.join(self.ranuras, "0"),
                        os.path.join(self.ranuras, "07"), os.path.join(self.ranuras, "dos"), self.ranuras):
            self._datos_bajo(carpeta)
            error = self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h")},
                                     accion="benchmark.ejecutar", huella="h")
            self.assertEqual(error["codigo"], "firma", carpeta)
            self.assertIn("no es válida", error["mensaje"], carpeta)
            self.assertEqual(self._alta(self.clave2)["error"]["codigo"], "ranura", carpeta)

    # ── Raíz de ranuras enlazada ─────────────────────────────────────────────────────
    def _raiz_con_enlace_fuera(self, nombre: str) -> tuple[str, str]:
        """Una ranura 3 válida en un directorio REAL fuera de la raíz esperada. Devuelve (raíz configurada, carpeta real
        de la ranura 3): «raiz» enlaza la propia raíz de ranuras; «intermedio» enlaza un componente de la ruta."""
        real = os.path.join(self.tmp, "fuera-" + nombre)
        carpeta = os.path.join(real, "ranuras", "3")
        os.makedirs(os.path.join(carpeta, "almacen"))
        if nombre == "raiz":
            enlace = os.path.join(self.tmp, "enlace-raiz")
            os.symlink(os.path.join(real, "ranuras"), enlace)
            return enlace, carpeta
        enlace = os.path.join(self.tmp, "enlace-intermedio")
        os.symlink(real, enlace)
        return os.path.join(enlace, "ranuras"), carpeta

    def test_alta_con_raiz_de_ranuras_enlazada_falla_cerrado(self):
        """`builds/ranuras` es un enlace a una ranura válida fuera de la raíz: el alta y la verificación no la aceptan."""
        raiz, carpeta = self._raiz_con_enlace_fuera("raiz")
        self.enter_context(mock.patch.object(firmas_ranuras, "RAIZ_RANURAS", raiz))
        self._datos_bajo(carpeta)
        with self.assertRaises(ValueError):
            self.f.raiz_ranura()
        self.assertEqual(self._alta(self.clave2)["error"]["codigo"], "ranura")
        self.assertFalse(os.path.exists(os.path.join(carpeta, "almacen", self.f.REGISTRO_RANURA)))
        error = self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h")},
                                 accion="benchmark.ejecutar", huella="h")
        self.assertEqual(error["codigo"], "firma")
        self.assertIn("no es válida", error["mensaje"])

    def test_componente_intermedio_enlazado_falla_cerrado(self):
        """Un componente intermedio de la raíz (`<tmp>/enlace-intermedio` → fuera) es un enlace: también se rechaza."""
        raiz, carpeta = self._raiz_con_enlace_fuera("intermedio")
        self.enter_context(mock.patch.object(firmas_ranuras, "RAIZ_RANURAS", raiz))
        self._datos_bajo(carpeta)
        with self.assertRaises(ValueError):
            self.f.raiz_ranura()
        self.assertEqual(self._alta(self.clave2)["error"]["codigo"], "ranura")
        self.assertFalse(os.path.exists(os.path.join(carpeta, "almacen", self.f.REGISTRO_RANURA)))

    def test_raiz_de_ranuras_sin_enlaces_sigue_aceptandose(self):
        """Control: la misma ranura bajo una raíz real, sin enlaces, sí es la ranura de la firma."""
        almacen = self._ranura_completa(3)
        self.assertEqual(self.f.raiz_ranura(), os.path.realpath(almacen))

    # ── Aceptación: solo cuando TODO está en la misma ranura ───────────────────────────────────────────────────────
    def test_ranura_completa_acepta_solo_su_clave_y_su_almacen(self):
        almacen = self._ranura_completa(2)
        self.assertIsNone(self.f.registrar_ranura({"version_contrato": 1, "clave_publica": self.clave2.publica})["error"])
        buena = self.firma(self.clave2, "benchmark.ejecutar", "sha256:h", dominio="ranura:2")
        self.assertIsNone(self.f.verificar({"firma": buena}, accion="benchmark.ejecutar", huella="sha256:h"))
        self.assertIn("ya se usó", self.f.verificar({"firma": buena}, accion="benchmark.ejecutar", huella="sha256:h")["mensaje"])
        self.assertTrue(os.path.isfile(os.path.join(almacen, self.f.REGISTRO_RANURA)))
        self.assertFalse(os.path.exists(os.path.join(self.almacen3, self.f.REGISTRO_RANURA)))
        self._ranura_completa(3)
        otra = self.firma(self.clave2, "benchmark.ejecutar", "sha256:h", dominio="ranura:3")
        self.assertEqual(self.f.verificar({"firma": otra}, accion="benchmark.ejecutar", huella="sha256:h")["codigo"], "firma")

    def test_la_firma_de_ranura_firma_su_dominio(self):
        """En la ranura solo vale la firma v2 con `ranura:<n>` de ESA ranura; la v1 (formato real) no."""
        self._ranura_completa(2)
        self.assertIn("alta_ranura", self._alta(self.clave2))
        v1 = self.firma(self.clave2, "benchmark.ejecutar", "sha256:h")
        self.assertIsNotNone(self.f.verificar({"firma": v1}, accion="benchmark.ejecutar", huella="sha256:h"),
                             "una firma sin dominio (la del formato real) se aceptó en la ranura")
        for dominio in ("ranura:3", "real"):
            ajena = self.firma(self.clave2, "benchmark.ejecutar", "sha256:h", dominio=dominio)
            self.assertIsNotNone(self.f.verificar({"firma": ajena}, accion="benchmark.ejecutar", huella="sha256:h"),
                                 dominio)
        buena = self.firma(self.clave2, "benchmark.ejecutar", "sha256:h", dominio="ranura:2")
        self.assertIsNone(self.f.verificar({"firma": buena}, accion="benchmark.ejecutar", huella="sha256:h"))

    def test_la_firma_de_ranura_no_vale_por_la_via_real(self):
        """Aunque la misma clave tenga permiso real, una firma de ranura no se acepta por la vía real."""
        for nombre in (self.f.ESTADO, self.f.NONCES):
            with contextlib.suppress(FileNotFoundError):
                os.unlink(rutas.estado_firmas(nombre))
        self.f.registrar({"version_contrato": 1, "clave_publica": self.principal.publica})
        de_ranura = self.firma(self.principal, "benchmark.ejecutar", "sha256:h", dominio="ranura:2")
        self.assertIsNotNone(self.f.verificar({"firma": de_ranura}, accion="benchmark.ejecutar", huella="sha256:h"))
        real_v2 = self.firma(self.principal, "benchmark.ejecutar", "sha256:h", dominio="real")
        self.assertIsNone(self.f.verificar({"firma": real_v2}, accion="benchmark.ejecutar", huella="sha256:h"))
        real_v1 = self.firma(self.principal, "benchmark.ejecutar", "sha256:h")
        self.assertIsNone(self.f.verificar({"firma": real_v1}, accion="benchmark.ejecutar", huella="sha256:h"))

    def test_ranura_no_acepta_la_clave_principal(self):
        self.f.registrar({"version_contrato": 1, "clave_publica": self.principal.publica})
        self._ranura_completa(2)
        self._alta(self.clave2)
        ajena = self.firma(self.principal, "benchmark.ejecutar", "sha256:h")
        self.assertEqual(self.f.verificar({"firma": ajena}, accion="benchmark.ejecutar", huella="sha256:h")["codigo"], "firma")

    def test_ranura_sin_clave_o_sin_firma_se_rechaza(self):
        self._ranura_completa(2)
        self.assertIn("no hay una clave", self.f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", "h")},
                                                           accion="benchmark.ejecutar", huella="h")["mensaje"])
        self._alta(self.clave2)
        self.assertIn("hace falta", self.f.verificar({"confirmado": True}, accion="benchmark.ejecutar", huella="h")["mensaje"])

    def test_alta_valida_entrada_y_clave(self):
        self._ranura_completa(2)
        self.assertEqual(self.f.registrar_ranura({"version_contrato": 1, "clave_publica": self.clave2.publica, "x": 1})
                         ["error"]["codigo"], "entrada")
        self.assertEqual(self.f.registrar_ranura({"version_contrato": 1, "clave_publica": "no-es-clave"})["error"]["codigo"],
                         "clave")
        self.assertFalse(os.path.exists(os.path.join(self.almacen2, self.f.REGISTRO_RANURA)))

    def test_registro_de_ranura_con_enlace_o_permisos_abiertos_se_rechaza(self):
        self._ranura_completa(2)
        self._alta(self.clave2)
        ruta = os.path.join(self.almacen2, self.f.REGISTRO_RANURA)
        firma = self.firma(self.clave2, "benchmark.ejecutar", "h")
        os.chmod(ruta, 0o644)
        self.assertIn("no es válido", self.f.verificar({"firma": firma}, accion="benchmark.ejecutar", huella="h")["mensaje"])
        copia = os.path.join(self.tmp, "copia.json")
        os.replace(ruta, copia)
        os.symlink(copia, ruta)
        self.assertIn("no es válido", self.f.verificar({"firma": firma}, accion="benchmark.ejecutar", huella="h")["mensaje"])
        self.assertEqual(self._alta(self.atacante)["error"]["codigo"], "registro")


if __name__ == "__main__":
    unittest.main()


DRIVER_RAICES = r"""
import json, os
from gestor_modelos import firmas, rutas
salida = {nombre: os.path.realpath(ruta) for nombre, ruta in firmas._rutas_datos().items()
          if nombre not in ("CONFIG_DIR_RAICES", "RAICES_CONFIG")}
salida["NVME"] = os.path.realpath(rutas.NVME)
salida["BRIDA_TMP"] = os.path.realpath(rutas.BRIDA_TMP)
print(json.dumps(salida))
"""


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRaicesEnPrueba(unittest.TestCase):
    """En PRUEBA ninguna raíz de datos sale del almacén de pruebas. INSTANCIAS y USO van al sandbox siempre; el volumen
    (NVME) va al sandbox solo con `GESTOR_PRUEBA_RAIZ`. La suite la exporta para TODOS los archivos: ninguna prueba
    abre el volumen real."""

    def setUp(self):
        self.sandbox = tempfile.mkdtemp(prefix="raices-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.sandbox, True)

    def _importar(self, codigo: str, **entorno) -> subprocess.CompletedProcess:
        base = {k: v for k, v in os.environ.items() if k not in ("GESTOR_PRUEBA_RAIZ", "GESTOR_PRUEBA", "GESTOR_TEST_INTERNO")}
        return subprocess.run([sys.executable, "-c", codigo], cwd=LIB, capture_output=True, text=True,
                              env={**base, "PYTHONPATH": LIB, "PYTHONDONTWRITEBYTECODE": "1", **entorno})

    def test_registro_ausente_en_prueba_no_exige_el_volumen_real(self):
        codigo = r"""
from unittest import mock
from gestor_modelos import firmas, rutas
with mock.patch.object(rutas, "exigir_nvme", side_effect=AssertionError("consultó el volumen real")) as exigir:
    registro = firmas._registro()
    assert registro["registrada_alguna_vez"] is False
    assert registro["claves"] == []
    exigir.assert_not_called()
"""
        r = self._importar(codigo, GESTOR_PRUEBA=self.sandbox)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])

    def test_con_nvme_de_prueba_todas_las_raices_de_datos_quedan_bajo_el_sandbox(self):
        nvme = os.path.join(self.sandbox, "nvme")
        os.makedirs(nvme)
        r = self._importar(DRIVER_RAICES, GESTOR_PRUEBA=self.sandbox, GESTOR_PRUEBA_RAIZ=nvme)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        raices = json.loads(r.stdout)
        self.assertEqual(raices["NVME"], os.path.realpath(nvme))
        espacio = raices.pop("BRIDA_TMP")
        for nombre, ruta in raices.items():
            self.assertEqual(os.path.commonpath((ruta, espacio)), espacio, f"{nombre} sale del almacén de pruebas: {ruta}")

    def test_el_nombre_antiguo_de_la_variable_sigue_aislando_y_manda_el_nuevo(self):
        carpetas = [os.path.join(self.sandbox, nombre) for nombre in ("antigua", "nueva")]
        for carpeta in carpetas:
            os.makedirs(carpeta)
        variables = {"GESTOR_PRUEBA": self.sandbox, "GESTOR_NVME_PRUEBA": carpetas[0]}
        for esperada in carpetas:
            r = self._importar(DRIVER_RAICES, **variables)
            self.assertEqual(r.returncode, 0, r.stderr[-2000:])
            self.assertEqual(json.loads(r.stdout)["NVME"], os.path.realpath(esperada))
            variables["GESTOR_PRUEBA_RAIZ"] = carpetas[1]

    def test_sin_nvme_de_prueba_el_volumen_sigue_siendo_el_real_y_se_nota(self):
        """Sin la variable el volumen sigue siendo el real (la variable es opcional para quien la lance fuera de la
        suite) y NVME queda fuera del almacén: por eso raiz_ranura rechaza."""
        r = self._importar(DRIVER_RAICES, GESTOR_PRUEBA=self.sandbox)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        raices = json.loads(r.stdout)
        espacio = raices.pop("BRIDA_TMP")
        self.assertNotEqual(os.path.commonpath((raices["NVME"], espacio)), espacio)

    def test_nvme_de_prueba_exige_prueba_aislada_y_una_subcarpeta_del_sandbox(self):
        nvme = os.path.join(self.sandbox, "nvme")
        os.makedirs(nvme)
        fuera = os.path.join(rutas.NVME_PRUEBAS, "fuera-del-sandbox")
        os.makedirs(fuera, exist_ok=True)
        self.addCleanup(shutil.rmtree, fuera, True)
        casos = {
            "sin GESTOR_PRUEBA": {"GESTOR_PRUEBA_RAIZ": nvme},
            "el propio sandbox": {"GESTOR_PRUEBA": self.sandbox, "GESTOR_PRUEBA_RAIZ": self.sandbox},
            "fuera del sandbox": {"GESTOR_PRUEBA": self.sandbox, "GESTOR_PRUEBA_RAIZ": fuera},
            "inexistente": {"GESTOR_PRUEBA": self.sandbox,
                            "GESTOR_PRUEBA_RAIZ": os.path.join(self.sandbox, "no-existe")},
            "volumen real": {"GESTOR_PRUEBA": self.sandbox, "GESTOR_PRUEBA_RAIZ": rutas.NVME},
        }
        for nombre, entorno in casos.items():
            r = self._importar("import gestor_modelos.rutas", **entorno)
            self.assertNotEqual(r.returncode, 0, nombre)
            self.assertIn("GESTOR_PRUEBA_RAIZ", r.stderr, nombre)

    def test_instancias_y_uso_no_apuntan_al_sistema_real(self):
        real = os.path.realpath(os.path.join(os.path.expanduser("~"), ".config", "modelos-locales"))
        self.assertFalse(os.path.realpath(rutas.INSTANCIAS).startswith(real + os.sep))
        self.assertFalse(os.path.realpath(rutas.USO).startswith(real + os.sep))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRevocacionClaveBrida(unittest.TestCase):
    # Reutiliza solo los helpers de TestFirmasRanura (sin repetir sus pruebas).
    setUp = TestFirmasRanura.setUp
    enter_context = TestFirmasRanura.enter_context
    _almacen = TestFirmasRanura._almacen
    firma = TestFirmasRanura.firma
    """Tras revocar «Brida Pruebas» por la orden del backend (con confirmación del operador), una firma con esa clave se
    rechaza; la clave principal sigue aceptada. Todo en el sandbox: no toca el registro real."""

    def _firma_operador(self, clave, partes):
        fecha = self.f.datetime.datetime.now(self.f.datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        valor = clave.firmar(self.f.mensaje(partes, fecha, nonce, prefijo=self.f.PREFIJO_OPERADOR))
        return {"firmante": "operador", "algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": nonce, "valor": valor}

    def _huella(self, clave):
        return self.f._huella_clave(self.f._der_clave(clave.publica))

    def test_firma_con_clave_revocada_se_rechaza_y_la_principal_sigue(self):
        f = self.f
        h_pr, h_pp = self._huella(self.clave2), self._huella(self.principal)
        claves = [f._entrada_clave("Brida instalada", self.principal.publica, h_pp, "2026-12-03 00:00:00",
                                   ambito={"tipo": "real"}, acciones=list(f.ACCIONES)),
                  f._entrada_clave("Brida Pruebas", self.clave2.publica, h_pr, "2026-12-03 00:00:01",
                                   ambito={"tipo": "real"}, acciones=["benchmark.ejecutar"])]
        for nombre in (f.ESTADO, f.ESTADO_OPERADOR):
            with contextlib.suppress(FileNotFoundError):
                os.unlink(rutas.estado_firmas(nombre))
        # Una secundaria con permisos exige el sello de un operador avalado por la principal.
        f._guardar_registro(f._crear_registro([claves[0], {**claves[1], "ambito": {"tipo": "sin_asignar"},
                                                             "acciones": []}], h_pp, alguna_vez=True))
        aval = self.firma(self.principal, "operador.registrar", self._huella(self.atacante))
        self.assertIsNone(f.registrar_operador({"version_contrato": 1, "clave_publica": self.atacante.publica,
                                                "confirmacion": {"firma": aval}})["error"])
        registro = f._crear_registro(claves, h_pp, alguna_vez=True, generacion=1)
        fecha = f.datetime.datetime.now(f.datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        sello = {"firmante": "operador", "huella_operador": self._huella(self.atacante), "algoritmo": f.ALGORITMO,
                 "fecha": fecha, "nonce": nonce,
                 "valor": self.atacante.firmar(f.mensaje((f.huella_registro(registro), "1"), fecha, nonce,
                                                         prefijo=f.PREFIJO_SELLO_REGISTRO))}
        f._guardar_registro(registro, sello)

        huella_accion = "sha256:accion-de-prueba"
        self.assertIsNone(f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", huella_accion)},
                                      accion="benchmark.ejecutar", huella=huella_accion),
                          "antes de revocar, la clave de Pruebas debe aceptarse (control del propio test)")

        partes = ("firma.brida.revocar", "Brida Pruebas", h_pr)
        confirmacion = {"confirmado": True, "huella": h_pr, "firma": self._firma_operador(self.atacante, partes)}
        r = f.revocar_clave_local({"version_contrato": 1, "huella_clave": h_pr, "confirmacion": confirmacion})
        self.assertIsNone(r["error"], r)
        self.assertEqual(next(x for x in f._registro()["claves"] if x["huella_clave"] == h_pr)["estado"], "revocada")

        rechazo = f.verificar({"firma": self.firma(self.clave2, "benchmark.ejecutar", huella_accion)},
                              accion="benchmark.ejecutar", huella=huella_accion)
        self.assertIsNotNone(rechazo, "una firma con la clave revocada no debe aceptarse")
        self.assertEqual(rechazo["codigo"], "firma")
        self.assertIsNone(f.verificar({"firma": self.firma(self.principal, "benchmark.ejecutar", huella_accion)},
                                      accion="benchmark.ejecutar", huella=huella_accion))

    def test_la_orden_de_revocacion_esta_cableada_en_app_api(self):
        import io
        from gestor_modelos import app_api
        huella = "sha256:" + "0" * 32   # bien formada, pero no está en el registro de la prueba
        entrada = {"version_contrato": 1, "huella_clave": huella,
                   "confirmacion": {"confirmado": True, "huella": huella, "firma": {"firmante": "operador"}}}
        salida = app_api.despachar(["firma", "brida", "revocar", "--json-stdin"], stdin=io.StringIO(__import__("json").dumps(entrada)))
        self.assertEqual(salida["error"]["codigo"], "estado", salida)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCierreVentanaRanura(unittest.TestCase):
    """ALTA: carrera entre la comprobación de la ranura y su uso. Cada prueba cambia un nombre de la ranura DESPUÉS de
    fijarla y ANTES de que el backend lo use; sin el arreglo (identidades por descriptor y revalidación) la firma se
    aceptaría o leería el registro del atacante. Determinista: sin hilos ni esperas."""
    setUp = TestFirmasRanura.setUp
    enter_context = TestFirmasRanura.enter_context
    _almacen = TestFirmasRanura._almacen
    _datos_bajo = TestFirmasRanura._datos_bajo
    _ranura_completa = TestFirmasRanura._ranura_completa
    _alta = TestFirmasRanura._alta
    _registro_escrito_a_mano = TestFirmasRanura._registro_escrito_a_mano
    firma = TestFirmasRanura.firma

    def _fuera(self, nombre: str) -> str:
        """Un directorio real FUERA de la ranura (el destino del enlace del atacante)."""
        ruta = os.path.join(self.tmp, "fuera-" + nombre)
        os.makedirs(ruta, exist_ok=True)
        return ruta

    def test_dato_redirigido_tras_fijar_la_ranura_se_rechaza_antes_de_aceptar(self):
        """La firma legítima pasa la comprobación, pero entre la firma y la aceptación un dato de la ranura se cambia por
        un enlace hacia fuera: la revalidación lo detecta y la firma se rechaza."""
        almacen = self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])
        carpeta = os.path.dirname(almacen)
        nvme = rutas.NVME
        real = firmas_verificacion._comprobar

        def atacar(*args, **kwargs):
            resultado = real(*args, **kwargs)
            os.rename(nvme, nvme + ".bak")
            os.symlink(self._fuera("nvme"), nvme)
            return resultado

        with mock.patch.object(firmas_verificacion, "_comprobar", side_effect=atacar):
            error = self.f.verificar({"firma": self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                     accion="benchmark.ejecutar", huella="h")
        self.assertIsNotNone(error, "un dato redirigido durante la verificación no debe aceptarse")
        self.assertEqual(error["codigo"], "firma")
        self.assertIn("cambió", error["mensaje"])
        self.assertTrue(os.path.islink(nvme) and os.path.dirname(nvme) == carpeta)

    def test_registro_leido_por_nombre_tras_fijar_no_puede_aceptar_una_clave_ajena(self):
        """Carrera sobre el almacén: tras fijar la ranura, el almacén se reemplaza por un enlace a otro con la clave del
        atacante. El registro se lee por el descriptor fijado, así que la clave del atacante no cuenta y se rechaza."""
        almacen = self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])
        atacante_dir = self._fuera("almacen-atacante")
        self._registro_escrito_a_mano(atacante_dir, self.atacante)
        real = firmas_ranuras._cargar_registro_ranura

        def redirigir(pin):
            os.rename(almacen, almacen + ".bak")
            os.symlink(atacante_dir, almacen)
            return real(pin)

        with mock.patch.object(firmas_ranuras, "_cargar_registro_ranura", side_effect=redirigir):
            error = self.f.verificar({"firma": self.firma(self.atacante, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                     accion="benchmark.ejecutar", huella="h")
        self.assertIsNotNone(error, "el registro del atacante (por nombre) no debe aceptar su firma")
        self.assertEqual(error["codigo"], "firma")

    def test_dato_ausente_al_fijar_y_creado_despues_no_invalida_la_firma(self):
        """La app crea carpetas de datos (p. ej. firmas-privadas) que no existían al fijar la ranura. Lo creado en un
        sitio seguro (ancestros sin cambios) no es una redirección y la firma legítima se acepta."""
        self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])
        carpeta_datos = rutas.FIRMAS_PRUEBA
        if os.path.isdir(carpeta_datos):
            os.rmdir(carpeta_datos)
        real = firmas_verificacion._verificar_ranura

        def crear_dato(*args, **kwargs):
            resultado = real(*args, **kwargs)
            os.makedirs(carpeta_datos, mode=0o700, exist_ok=True)   # puede crearla ya la propia verificación
            return resultado

        with mock.patch.object(firmas_verificacion, "_verificar_ranura", side_effect=crear_dato):
            error = self.f.verificar({"firma": self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                     accion="benchmark.ejecutar", huella="h")
        self.assertIsNone(error, "un dato que aparece tras fijar la ranura no debe rechazar la firma")
        self.assertTrue(os.path.isdir(carpeta_datos) and not os.path.islink(carpeta_datos))

    def test_dato_ausente_al_fijar_creado_como_enlace_fuera_se_rechaza(self):
        """El mismo caso, pero el dato aparece como enlace hacia fuera de la ranura: se rechaza."""
        self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])
        carpeta_datos = rutas.FIRMAS_PRUEBA
        if os.path.isdir(carpeta_datos):
            os.rmdir(carpeta_datos)
        destino = self._fuera("firmas-atacante")
        real = firmas_verificacion._verificar_ranura

        def enlazar(*args, **kwargs):
            resultado = real(*args, **kwargs)
            if os.path.isdir(carpeta_datos) and not os.path.islink(carpeta_datos):
                os.rmdir(carpeta_datos)   # puede haberla creado ya la propia verificación
            os.symlink(destino, carpeta_datos)
            return resultado

        with mock.patch.object(firmas_verificacion, "_verificar_ranura", side_effect=enlazar):
            error = self.f.verificar({"firma": self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                     accion="benchmark.ejecutar", huella="h")
        self.assertIsNotNone(error, "un dato creado como enlace hacia fuera no debe aceptarse")
        self.assertEqual(error["codigo"], "firma")

    def test_control_sin_carrera_la_firma_legitima_sigue_aceptandose(self):
        self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])
        self.assertIsNone(self.f.verificar({"firma": self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                           accion="benchmark.ejecutar", huella="h"))

    def test_raiz_derivada_de_otro_nombre_de_volumen_y_enlazada_falla_cerrado(self):
        """La raíz sale del volumen de datos, no de una constante fija. Con otro nombre de volumen funciona; con la raíz
        enlazada falla cerrado (no cae en la config real). El volumen se resuelve al usarlo, así que la detección se
        sustituye por el volumen simulado."""
        vol = os.path.join(self.tmp, "OTROVOL")
        os.makedirs(os.path.join(vol, "AI"))
        raiz = os.path.join(vol, "DATOS_ANTIGUOS", "Brida", "builds", "ranuras")
        os.makedirs(os.path.join(raiz, "3", "almacen"))
        self.enter_context(mock.patch.object(firmas_ranuras, "RAIZ_RANURAS", None))
        self._sustituir_deteccion(os.path.join(vol, "AI"))
        self.assertEqual(self.f._raiz_ranuras_derivada(), raiz)
        self._datos_bajo(os.path.join(raiz, "3"))
        self.assertEqual(self.f.raiz_ranura(), os.path.join(raiz, "3", "almacen"))
        os.rename(raiz, raiz + ".real")
        os.symlink(raiz + ".real", raiz)
        with self.assertRaises(ValueError):
            self.f.raiz_ranura()
        self.assertIn("no es válida", self.f.verificar({"firma": self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                                      accion="benchmark.ejecutar", huella="h")["mensaje"])

    # ── La raíz de ranuras se resuelve al usarla, con el volumen real ──────────────────────────────────────────────
    def _sustituir_deteccion(self, nvme: str) -> None:
        """Sustituye la detección del volumen real (`rutas.nvme_real`) por `nvme`, un volumen simulado, y reinicia su
        caché: la resolución ocurre al usarla, no al importar. El volumen simulado nunca es `/Volumes`."""
        self.enter_context(mock.patch.object(rutas, "_NVME_REAL_PRUEBA", None))
        self.enter_context(mock.patch.object(rutas, "_detectar_nvme_real", lambda: nvme))

    def test_ranura_con_volumen_real_resuelto_devuelve_el_pin(self):
        """Con el volumen real resuelto al usarla (detección verificada), una ranura con todos
        sus datos bajo ella devuelve el pin. Con la raíz fijada al importar (02a194fc) ningún dato cae bajo la raíz
        del marcador y `_fijar_ranura` devolvía None: la ranura dejaba de comprobarse (falla abierto)."""
        vol = os.path.join(self.tmp, "VOLUMEN-REAL-SIMULADO")
        os.makedirs(os.path.join(vol, "AI"))
        self._sustituir_deteccion(os.path.join(vol, "AI"))
        raiz = os.path.join(vol, "DATOS_ANTIGUOS", "Brida", "builds", "ranuras")
        carpeta = os.path.join(raiz, "3")
        self._datos_bajo(carpeta)
        almacen = os.path.join(carpeta, "almacen")
        os.makedirs(almacen)
        self.enter_context(mock.patch.object(firmas_ranuras, "RAIZ_RANURAS", None))
        pin = firmas_ranuras._fijar_ranura()
        self.assertIsNotNone(pin, "todos los datos bajo la ranura del volumen resuelto deben fijar el pin")
        self.addCleanup(pin.cerrar)
        self.assertEqual(pin.almacen, os.path.realpath(almacen))
        self.assertEqual(self.f.raiz_ranura(), os.path.realpath(almacen))

    def test_volumen_real_sin_resolver_con_nvme_de_prueba_falla_cerrado(self):
        """Con `GESTOR_PRUEBA_RAIZ` activo (E2E de ranura) el volumen real debe resolverse. Si no
        se resuelve, `_fijar_ranura` falla cerrado con ValueError: la firma se rechaza («firma») y el alta responde
        «ranura» — nunca la config real teniendo datos de ranura (era el fallo abierto de 02a194fc)."""
        marcador = os.path.join(os.sep, "Volumes", rutas.NVME_NO_MONTADO, "AI")
        self._sustituir_deteccion(marcador)
        nvme = os.path.join(os.environ["GESTOR_PRUEBA"], "nvme-de-prueba")
        os.makedirs(nvme, exist_ok=True)
        with mock.patch.dict(os.environ, {"GESTOR_PRUEBA_RAIZ": nvme}):
            self.enter_context(mock.patch.object(firmas_ranuras, "RAIZ_RANURAS", None))
            with self.assertRaises(ValueError) as error:
                firmas_ranuras._fijar_ranura()
            self.assertIn("volumen real", str(error.exception))
            error_firma = self.f.verificar({"firma": self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                           accion="benchmark.ejecutar", huella="h")
            self.assertEqual(error_firma["codigo"], "firma")
            self.assertEqual(self._alta(self.principal)["error"]["codigo"], "ranura")

    def test_sin_nvme_de_prueba_el_volumen_sin_resolver_no_lanza(self):
        """La suite ejecuta firmas con PRUEBA sin ranura y sustituye `RAIZ_RANURAS` de forma explícita; si alguna
        prueba no lo hace y el volumen real no se resuelve, la raíz queda fuera de los datos y `_fijar_ranura`
        devuelve None (config real), sin excepción — la conducta de la suite se conserva."""
        marcador = os.path.join(self.tmp, "volumen-sin-resolver", "AI")
        self._sustituir_deteccion(marcador)
        with mock.patch.dict(os.environ):
            os.environ.pop("GESTOR_PRUEBA_RAIZ", None)
            self.enter_context(mock.patch.object(firmas_ranuras, "RAIZ_RANURAS", None))
            self.assertIsNone(firmas_ranuras._fijar_ranura())
            self.assertIsNone(self.f.raiz_ranura())

    def test_verificacion_con_ranura_sana_permite_el_efecto(self):
        self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])
        with self.f.verificacion({"firma": self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                 accion="benchmark.ejecutar", huella="h") as v:
            self.assertIsNone(v.error)
            self.assertIsNone(v.revalidar())

    def test_dato_redirigido_despues_de_verificar_no_llega_al_efecto(self):
        """La ranura queda fijada hasta el efecto. Un dato redirigido DESPUÉS de verificar y ANTES de la primera escritura se
        detecta en `revalidar()`, que el consumidor llama justo antes de escribir: el efecto no se ejecuta y no se escribe
        nada fuera de la ranura. (Riesgo residual: entre la revalidación y la E/S por nombre queda una ventana; cerrarla
        exige E/S por descriptores.)"""
        self._ranura_completa(3)
        self.assertIsNone(self._alta(self.principal)["error"])
        nvme = rutas.NVME
        fuera = self._fuera("nvme")
        with self.f.verificacion({"firma": self.firma(self.principal, "benchmark.ejecutar", "h", dominio="ranura:3")},
                                 accion="benchmark.ejecutar", huella="h") as v:
            self.assertIsNone(v.error)
            os.rename(nvme, nvme + ".bak")
            os.symlink(fuera, nvme)
            error = v.revalidar()
            self.assertIsNotNone(error, "un dato redirigido tras verificar no debe llegar al efecto")
            self.assertEqual(error["codigo"], "firma")
        self.assertEqual(os.listdir(fuera), [], "no debe escribirse nada fuera de la ranura")


class TestRaizDerivadaConEntornoDelEnvoltorio(unittest.TestCase):
    """La raíz de ranuras sale del volumen real resuelto al
    usarla (`rutas.nvme_real()`, detección verificada), nunca de `GESTOR_PRUEBA_RAIZ`, que apunta dentro de la ranura.
    La detección se sustituye por un volumen simulado hermano del sandbox: la prueba no toca ningún volumen real y
    conserva el invariante (con o sin `GESTOR_PRUEBA_RAIZ`, la raíz es la del volumen resuelto y no cae
    en el sandbox). Se comparaba contra un subproceso de producción; esa rama resolvía el
    volumen real de verdad, así que ahora la rama de producción queda cubierta por `test_raices` (`_asegurar_raices`)."""

    def setUp(self):
        from gestor_modelos import firmas
        self.f = firmas
        self.sandbox = tempfile.mkdtemp(prefix="raiz-envoltorio-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.sandbox, True)
        # Volumen simulado hermano del sandbox (el volumen real también está fuera del sandbox).
        self.volumen = tempfile.mkdtemp(prefix="volumen-simulado-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.volumen, True)

    def enter_context(self, cm):
        valor = cm.__enter__()
        self.addCleanup(cm.__exit__, None, None, None)
        return valor

    def test_raiz_con_nvme_de_prueba_es_la_del_volumen_resuelto(self):
        nvme = os.path.join(self.volumen, "AI")
        os.makedirs(nvme)
        os.makedirs(os.path.join(self.volumen, "DATOS_ANTIGUOS", "Brida"))
        self.enter_context(mock.patch.object(rutas, "_NVME_REAL_PRUEBA", None))
        self.enter_context(mock.patch.object(rutas, "_detectar_nvme_real", lambda: nvme))
        esperada = os.path.join(os.path.dirname(os.path.abspath(nvme)), "DATOS_ANTIGUOS", "Brida", "builds", "ranuras")
        self.assertEqual(self.f._raiz_ranuras_derivada(), esperada)
        nvme_prueba = os.path.join(self.sandbox, "nvme")
        os.makedirs(nvme_prueba)
        with mock.patch.dict(os.environ, {"GESTOR_PRUEBA_RAIZ": nvme_prueba}):
            self.assertEqual(self.f._raiz_ranuras_derivada(), esperada)
        self.assertFalse(esperada.startswith(self.sandbox + os.sep), esperada)

    def test_sin_datos_de_una_instalacion_anterior_la_raiz_es_la_de_este_mac_y_no_crea_nada(self):
        """Una instalación nueva no busca ni crea carpetas de desarrollo en el volumen de modelos."""
        nvme = os.path.join(self.volumen, "AI")
        os.makedirs(nvme)
        self.enter_context(mock.patch.object(rutas, "_NVME_REAL_PRUEBA", None))
        self.enter_context(mock.patch.object(rutas, "_detectar_nvme_real", lambda: nvme))
        self.assertEqual(self.f._raiz_ranuras_derivada(),
                         os.path.join(rutas.H, "Library", "Application Support", "Brida", "builds", "ranuras"))
        self.assertEqual(os.listdir(self.volumen), ["AI"])


class TestImportacionSinAccesoAVolumenes(unittest.TestCase):
    """Importar `rutas` y `firmas` en modo producción no toca ningún volumen. La raíz de ranuras
    se resuelve al usarla (`rutas.nvme_real`), no al importar: antes de la unidad, `firmas._VOLUMEN_DATOS` leía
    `rutas._NVME_REAL` al cargar el módulo y disparaba la verificación del almacenamiento durante la importación."""

    def test_importar_rutas_y_firmas_no_toca_ningun_volumen(self):
        temporal = tempfile.mkdtemp(prefix="importacion-sin-volumenes-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, temporal, True)
        casa = os.path.join(temporal, "casa")
        os.makedirs(casa)
        config = os.path.join(temporal, "almacenamiento.json")
        with open(config, "w", encoding="utf-8") as archivo:
            json.dump({"version": 1}, archivo)
        entorno = {k: v for k, v in os.environ.items() if not k.startswith("GESTOR_")}
        entorno.update({"HOME": casa, "TMPDIR": temporal, "PYTHONPATH": LIB, "PYTHONDONTWRITEBYTECODE": "1",
                        "BRIDA_ALMACENAMIENTO_CONFIG": config,
                        "BRIDA_VOLUMENES_RED": os.path.join(temporal, "registro-red.json")})
        paquete = os.path.join(LIB, "gestor_modelos")
        preludio = f'''\
import importlib.util, os, sys, types
gestor_modelos = types.ModuleType("gestor_modelos")
gestor_modelos.__path__ = [{paquete!r}]
gestor_modelos.__package__ = "gestor_modelos"
sys.modules["gestor_modelos"] = gestor_modelos
spec = importlib.util.spec_from_file_location("gestor_modelos.almacenamiento_config", os.path.join({paquete!r}, "almacenamiento_config.py"))
almacenamiento_config = importlib.util.module_from_spec(spec)
sys.modules["gestor_modelos.almacenamiento_config"] = almacenamiento_config
spec.loader.exec_module(almacenamiento_config)
'''
        script = preludio + '''
import importlib, os, time
accesos = []
def _es_volumen(ruta):
    ruta = os.fspath(ruta)
    return ruta == "/Volumes" or ruta.startswith("/Volumes" + os.sep)
listdir_real = os.listdir
def listdir_guardado(ruta):
    if _es_volumen(ruta):
        accesos.append(("listdir", os.fspath(ruta)))
    return listdir_real(ruta)
os.listdir = listdir_guardado
for _nombre in ("stat", "lstat"):
    _real = getattr(os, _nombre)
    def _guardar(ruta, _real=_real, _nombre=_nombre):
        if _es_volumen(ruta):
            accesos.append((_nombre, os.fspath(ruta)))
        return _real(ruta)
    setattr(os, _nombre, _guardar)
def verificar_guardado(*args, **kwargs):
    accesos.append(("verificar_volumen", str(args)))
    raise AssertionError("se verificó un volumen durante la importación")
almacenamiento_config.verificar_volumen = verificar_guardado
inicio = time.perf_counter()
rutas = importlib.import_module("gestor_modelos.rutas")
importlib.import_module("gestor_modelos.firmas")
elapsed = time.perf_counter() - inicio
print(f"IMPORT_S={elapsed:.3f} ACCESOS={len(accesos)} INICIALIZADAS={rutas._RAICES_INICIALIZADAS}")
assert elapsed < 1.0, "la importación excedió 1 s"
assert accesos == [], f"se tocó un volumen durante la importación: {accesos}"
assert rutas._RAICES_INICIALIZADAS is False, "las raíces se inicializaron durante la importación"
'''
        resultado = subprocess.run([sys.executable, "-c", script], cwd=LIB, env=entorno,
                                   capture_output=True, text=True, timeout=10)
        self.assertEqual(resultado.returncode, 0, resultado.stdout + resultado.stderr)
        self.assertIn("ACCESOS=0 INICIALIZADAS=False", resultado.stdout)
