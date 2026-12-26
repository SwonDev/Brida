"""Primitivas que no se cuelgan con un recurso de red caído (C1) y estado «sin verificar»."""

from __future__ import annotations

import os
import shutil
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import almacenamiento_config as ac
from gestor_modelos import inventario_almacenamientos as inv
from gestor_modelos import rutas


def _tabla(*montajes):
    return [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
            {"punto": "/System/Volumes/Data", "tipo": "apfs", "origen": "/dev/disk3s5"}, *montajes]


class _Base(unittest.TestCase):
    def setUp(self):
        ac._CACHE_SONDEO.clear()
        self.addCleanup(ac._CACHE_SONDEO.clear)
        # `mkdtemp` devuelve la ruta tal cual se pidió; en macOS `/var` es un enlace a `/private/var` y
        # `estado_ruta` resuelve cada tramo, así que el punto de montaje simulado dejaría de casar con la ruta
        # ya canonicalizada y todo se vería colgado. La raíz se toma ya resuelta y el punto de montaje es el mismo
        # texto que luego compara `montaje_de`.
        self.base = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.base, True)
        self.caido = os.path.join(self.base, "Caido")
        os.makedirs(self.caido)
        self.tabla = _tabla({"punto": self.caido, "tipo": "smbfs", "origen": "//u@192.0.2.10/BibliotecaCompartida"},
                            {"punto": os.path.join(self.base, "USB"), "tipo": "apfs", "origen": "/dev/disk9s1"})
        for parche in (mock.patch.object(ac, "montajes", return_value=self.tabla),
                       mock.patch.object(ac, "_GETFSSTAT", object())):
            parche.start()
            self.addCleanup(parche.stop)

    def _vigilar_toques(self):
        """Parches de os.stat/lstat/ismount/isdir que registran cualquier toque bajo el montaje caído."""
        tocadas = []
        reales = {"stat": os.stat, "lstat": os.lstat, "ismount": os.path.ismount, "isdir": os.path.isdir}

        def espia(nombre):
            def funcion(ruta, *a, **k):
                if os.fspath(ruta).startswith(self.caido):
                    tocadas.append((nombre, os.fspath(ruta)))
                return reales[nombre](ruta, *a, **k)
            return funcion

        parches = [mock.patch("os.stat", side_effect=espia("stat")), mock.patch("os.lstat", side_effect=espia("lstat")),
                   mock.patch("os.path.ismount", side_effect=espia("ismount")),
                   mock.patch("os.path.isdir", side_effect=espia("isdir"))]
        return parches, tocadas


class PrimitivasTests(_Base):
    def test_montaje_de_por_prefijo_mas_largo_sin_tocar_nada(self):
        self.assertEqual(ac.montaje_de(os.path.join(self.caido, "AI", "x"))["tipo"], "smbfs")
        self.assertEqual(ac.montaje_de(self.caido + "-otro")["punto"], "/")
        self.assertEqual(ac.montaje_de("/System/Volumes/Data/Users")["punto"], "/System/Volumes/Data")
        self.assertIsNone(ac.montaje_de("relativa"))

    def test_red_caida_es_inaccesible_sin_llamar_a_stat(self):
        parches, tocadas = self._vigilar_toques()
        with mock.patch.object(ac, "_responde", return_value=False) as sondeo:
            for parche in parches:
                parche.start()
            try:
                self.assertFalse(ac.ruta_accesible(os.path.join(self.caido, "AI")))
                self.assertIsNone(ac.realpath_seguro(os.path.join(self.caido, "AI", "models")))
            finally:
                for parche in parches:
                    parche.stop()
        self.assertEqual(tocadas, [])
        sondeo.assert_called_once_with("192.0.2.10", 445)   # la segunda consulta sale de la caché

    def test_local_es_accesible_y_red_viva_tambien(self):
        self.assertTrue(ac.ruta_accesible(os.path.join(self.base, "USB", "x")))
        self.assertTrue(ac.ruta_accesible(os.path.expanduser("~")))
        with mock.patch.object(ac, "_responde", return_value=True):
            self.assertTrue(ac.ruta_accesible(self.caido))

    def test_sin_montaje_que_la_contenga_no_es_accesible(self):
        with mock.patch.object(ac, "montajes", return_value=[]):
            self.assertFalse(ac.ruta_accesible("/Volumes/Algo"))

    def test_puertos_por_tipo_y_puerto_explicito(self):
        casos = (({"tipo": "smbfs", "origen": "//h/r"}, ("h", 445)), ({"tipo": "afpfs", "origen": "//h/r"}, ("h", 548)),
                 ({"tipo": "nfs", "origen": "h:/r"}, ("h", 2049)), ({"tipo": "smbfs", "origen": "//h:4450/r"}, ("h", 4450)),
                 ({"tipo": "webdav", "origen": "https://h/r"}, ("h", 443)),
                 ({"tipo": "webdav", "origen": "http://h/r"}, ("h", 80)))
        for montaje, esperado in casos:
            with self.subTest(montaje=montaje):
                self.assertEqual(ac._destino_sondeo(montaje), esperado)

    def test_sondeo_tcp_con_plazo(self):
        self.assertFalse(ac._responde("127.0.0.1", 1, plazo=0.5))   # puerto cerrado: rechazo inmediato

    def test_realpath_seguro_no_sigue_un_enlace_hacia_la_red_caida(self):
        enlace = os.path.join(self.base, "modelos")
        os.symlink(os.path.join(self.caido, "AI"), enlace)
        parches, tocadas = self._vigilar_toques()
        with mock.patch.object(ac, "_responde", return_value=False):
            for parche in parches:
                parche.start()
            try:
                self.assertIsNone(ac.realpath_seguro(os.path.join(enlace, "qwen.gguf")))
            finally:
                for parche in parches:
                    parche.stop()
        self.assertEqual(tocadas, [])
        self.assertEqual(ac.realpath_seguro(self.base), os.path.realpath(self.base))


class TablaRealTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "getfsstat es de macOS")
    def test_tabla_real_de_getfsstat(self):
        tabla = ac._leer_tabla_montajes()
        self.assertTrue(tabla)
        self.assertIn("/", [m["punto"] for m in tabla])
        self.assertTrue(ac.ruta_accesible(os.path.expanduser("~")))


class ImportDeRutasTests(_Base):
    """Lo que corre al importar `rutas` no abre sockets y no se cuelga con un montaje de red caído.

    Antes la garantía era «no tocar el montaje», decidida con una sonda TCP; importar ya no puede abrir conexiones, así
    que el recurso se toca solo con un `stat` en un hilo con plazo y un montaje caído cuesta un único plazo."""

    def _colgar_el_montaje(self):
        """`os.stat` bajo el montaje caído espera (como el núcleo con SMB caído) hasta el final de la prueba."""
        liberar = threading.Event()
        stat_real = os.stat

        def stat(ruta, *a, **k):
            if os.fspath(ruta).startswith(self.caido):
                liberar.wait(30)
            return stat_real(ruta, *a, **k)

        def soltar():
            liberar.set()
            limite = time.monotonic() + 5
            while rutas._EN_VUELO and time.monotonic() < limite:
                time.sleep(0.01)
            rutas._SONDAS.clear()

        rutas._SONDAS.clear()
        for parche in (mock.patch("os.stat", side_effect=stat),
                       mock.patch.object(ac, "_responde", side_effect=AssertionError("importar no abre conexiones"))):
            parche.start()
            self.addCleanup(parche.stop)
        self.addCleanup(soltar)

    def test_detectar_no_se_cuelga_con_un_montaje_caido(self):
        os.makedirs(os.path.join(self.caido, "AI"))
        os.makedirs(os.path.join(self.caido, "datos-legados", "proyecto"))
        self._colgar_el_montaje()
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("BRIDA_DATA_ROOT", None)
            os.environ.pop("BRIDA_PROJECT_ROOT", None)
            inicio = time.monotonic()
            nvme = rutas._detectar_nvme(raiz_volumenes=self.base, verificar_montaje=lambda r: True)
            self.assertFalse(rutas.estado_con_contenido(os.path.join(self.caido, "estado")))
            transcurrido = time.monotonic() - inicio
        self.assertLess(transcurrido, rutas.PLAZO_SONDA_S + 0.8)   # un solo plazo: el resto sale del montaje en vuelo
        self.assertIn(rutas.NVME_NO_MONTADO, nvme)

    def test_raiz_configurada_en_red_caida_se_difiere_sin_colgarse(self):
        raiz = os.path.join(self.caido, "AI")
        self._colgar_el_montaje()
        inicio = time.monotonic()
        self.assertEqual(rutas._normalizar_raiz("nvme", raiz), raiz)
        self.assertEqual(rutas._normalizar_raiz("generaciones", raiz), raiz)
        self.assertLess(time.monotonic() - inicio, rutas.PLAZO_SONDA_S + 0.8)

    def test_red_viva_se_detecta_sin_abrir_conexiones(self):
        """El montaje SMB del usuario sigue siendo la biblioteca: el `stat` acotado contesta y no hace falta TCP."""
        os.makedirs(os.path.join(self.caido, "AI"))
        rutas._SONDAS.clear()
        self.addCleanup(rutas._SONDAS.clear)
        with mock.patch.object(ac, "_responde", side_effect=AssertionError("importar no abre conexiones")):
            nvme = rutas._detectar_nvme(raiz_volumenes=self.base, verificar_montaje=lambda r: True)
        self.assertEqual(nvme, os.path.join(self.caido, "AI"))


class SinVerificarTests(_Base):
    def test_volumen_de_red_caido_no_conectado_sin_tocarlo(self):
        parches, tocadas = self._vigilar_toques()
        with mock.patch.object(ac, "_responde", return_value=False):
            for parche in parches:
                parche.start()
            try:
                estado = ac.verificar_volumen({"ruta": os.path.join(self.caido, "AI"),
                                               "uuid": "red:smbfs://192.0.2.10/BibliotecaCompartida"})
            finally:
                for parche in parches:
                    parche.stop()
        self.assertEqual((estado["estado"], tocadas), (ac.NO_CONECTADO, []))

    def test_marca_que_no_cuadra_es_sin_verificar_con_motivo(self):
        raiz = os.path.join(self.caido, "AI")
        os.makedirs(raiz)
        es_montaje = Path.is_mount
        with mock.patch.object(ac, "_responde", return_value=True), \
             mock.patch.object(Path, "is_mount", new=lambda p: str(p) == self.caido or es_montaje(p)), \
             mock.patch.object(ac, "_leer_statfs",
                               return_value=type("D", (), {"f_mntonname": os.fsencode(self.caido)})()), \
             mock.patch.object(ac, "_es_el_volumen_esperado", return_value=True), \
             mock.patch.object(ac, "verificar_token_red", return_value="su marca de identidad no coincide"):
            estado = ac.verificar_volumen({"ruta": raiz, "uuid": "red:smbfs://192.0.2.10/BibliotecaCompartida"})
            self.assertIsNone(ac._raiz_montada({"ruta": raiz, "uuid": "red:smbfs://192.0.2.10/BibliotecaCompartida"}))
        self.assertEqual(estado["estado"], ac.SIN_VERIFICAR)
        self.assertEqual(estado["punto"], Path(self.caido))
        self.assertEqual(estado["motivo"], "su marca de identidad no coincide")

    def test_presencia_y_datos_de_una_ruta_de_red_no_comparten_cache(self):
        """Preguntar si la ruta responde no puede dejar un «si» que `stat_acotado` lea como «no contesta», ni al revés."""
        raiz = os.path.join(self.caido, "AI")
        os.makedirs(raiz)
        rutas._SONDAS.clear()
        self.addCleanup(rutas._SONDAS.clear)
        with mock.patch.object(ac, "_responde", return_value=True):
            for _ in range(2):
                self.assertEqual(rutas._sonda("stat", raiz, rutas._stat_responde, rutas.PLAZO_SONDA_S), rutas.SI)
                estado, info = rutas.stat_acotado(raiz)
                self.assertEqual(estado, rutas.SI)
                self.assertTrue(os.path.isdir(raiz) and info is not None)

    def test_inventario_lo_lista_con_papel_sin_verificar(self):
        volumen = {"punto": "/Volumes/BibliotecaCompartida", "dispositivos": {9}, "tipo": "red",
                   "id": "red:smbfs://192.0.2.10/BibliotecaCompartida", "nombre": "BibliotecaCompartida", "libre_bytes": 1, "total_bytes": 2}
        resultado = inv.construir(
            volumenes=[volumen], bibliotecas=[], modelos={}, motores={}, fecha="x",
            troncal={"raiz": "/Volumes/BibliotecaCompartida", "id": "red:smbfs://192.0.2.10/BibliotecaCompartida", "nombre": "BibliotecaCompartida",
                     "verificado": False, "motivo": "el volumen es de solo lectura"},
            dispositivo_de={"/Volumes/BibliotecaCompartida": 9}.get)
        entrada = resultado["almacenamientos"][0]
        self.assertEqual(entrada["papeles"], ["sin_verificar"])
        self.assertEqual(entrada["motivo"], "el volumen es de solo lectura")

    def test_volumenes_montados_omite_la_red_caida(self):
        tabla = _tabla({"punto": "/Volumes/Caido", "tipo": "smbfs", "origen": "//h/r"})
        with mock.patch.object(ac, "montajes", return_value=tabla), \
             mock.patch.object(ac, "_responde", return_value=False), \
             mock.patch.object(inv, "_dispositivo", wraps=inv._dispositivo) as dispositivo:
            volumenes = inv.volumenes_montados("/Volumes", tabla)
        self.assertEqual([v["id"] for v in volumenes], ["interno"])
        self.assertNotIn(mock.call("/Volumes/Caido"), dispositivo.call_args_list)


if __name__ == "__main__":
    unittest.main()
