"""El vigilante continúa sin el almacenamiento troncal y avisa con su nombre."""

from __future__ import annotations

import json
import os
import shutil
import tempfile
import unittest
import importlib.util
from importlib.machinery import SourceFileLoader
from unittest import mock

from gestor_modelos import almacenamiento_config, rutas

LIB = os.environ.get("GESTOR_LIB") or os.path.dirname(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

BRIDA = {"version": 1, "troncal": {"nombre": "DatosPrueba", "ruta": "/Volumes/DatosPrueba",
                                   "uuid": "red:smbfs://192.0.2.10/DatosPrueba"}}


def _estado(estado, raiz=None, motivo=None):
    return {"estado": estado, "raiz": raiz, "punto": raiz, "motivo": motivo}


def _cargar_vigilante():
    """Carga el vigilante del borrador (o el que indique GESTOR_VIGILANTE), no el instalado."""
    ruta = os.environ.get("GESTOR_VIGILANTE") or os.path.join(LIB, "bin", "modelos-vigilante")
    nombre = "modelos_vigilante_prueba"
    spec = importlib.util.spec_from_loader(nombre, SourceFileLoader(nombre, ruta))
    if spec is None or spec.loader is None:
        raise ImportError(f"No se pudo cargar el vigilante de pruebas: {ruta}")
    modulo = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(modulo)
    return modulo


class VigilanteSinNvmeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # HOME desechable: el vigilante nunca consulta Brida instalada.
        pruebas = os.environ.get("GESTOR_PRUEBA")
        if not pruebas or not os.path.isdir(pruebas):
            raise RuntimeError("la prueba exige un GESTOR_PRUEBA existente")
        cls.home = tempfile.mkdtemp(prefix="home-vigilante-", dir=pruebas)
        cls.addClassCleanup(shutil.rmtree, cls.home, True)
        previo = os.environ.get("HOME")
        os.environ["HOME"] = cls.home
        try:
            cls.vg = _cargar_vigilante()
        finally:
            if previo is None:
                os.environ.pop("HOME", None)
            else:
                os.environ["HOME"] = previo

    def setUp(self):
        pruebas = os.environ.get("GESTOR_PRUEBA")
        if not pruebas or not os.path.isdir(pruebas):
            self.fail("la prueba exige un GESTOR_PRUEBA existente")
        self.dir = tempfile.mkdtemp(prefix="vigilante-", dir=pruebas)
        self.addCleanup(shutil.rmtree, self.dir, True)
        vg = self.vg
        parches = [
            mock.patch.object(vg, "DIR", self.dir),
            mock.patch.object(vg, "ESTADO", os.path.join(self.dir, "vigilante.json")),
            mock.patch.object(vg, "VERSIONES", os.path.join(self.dir, "versiones.json")),
            mock.patch.object(vg, "DETECTADOS", os.path.join(self.dir, "detectados.json")),
            # NVME y la caché de HF derivada de ella se congelan al importar el script (51). Si solo se
            # parchea rutas.NVME, vg.HUB seguiría apuntando a la caché real y el caso de «caché
            # inaccesible» no sería hermético: se parchean ambos al mismo árbol aislado y ausente.
            mock.patch.object(vg.rutas, "NVME", os.path.join(self.dir, "__nvme_no_montado__", "AI")),
            mock.patch.object(vg, "HUB", os.path.join(self.dir, "__nvme_no_montado__", "AI", "huggingface", "hub")),
            mock.patch.object(vg, "notificar"),
            mock.patch.object(vg, "log"),
            mock.patch.object(vg, "cargar_json", side_effect=self._cargar_json),
            mock.patch.object(vg.mc, "catalogo", return_value={}),
            mock.patch.object(vg.mc, "estado", return_value={"modelos": [], "sueltos": [], "wired_gib": 0}),
            mock.patch.object(vg, "recortar_registros"),
            mock.patch.object(vg, "extras_uso"),
            mock.patch.object(vg, "vigilar_pruebas_pesadas"),
            mock.patch.object(vg, "vigilar_comparativas"),
            mock.patch.object(vg, "detectar_hf", return_value=[]),
            # Nada de red, descargas ni trabajos de fondo desde una prueba.
            mock.patch("gestor_modelos.descargas.revisar", return_value=False),
            mock.patch("gestor_modelos.novedades.quizas_recoger_x", return_value=False),
            mock.patch("gestor_modelos.descubrir_x.quizas_recoger", return_value=False),
            mock.patch("gestor_modelos.actualizaciones.quizas_comprobar", return_value=False),
            mock.patch("gestor_modelos.motores_integrados.quizas_integrar", return_value=False),
            mock.patch("gestor_modelos.hardware.anotar_wired_reposo"),
            mock.patch("gestor_modelos.guardia_agentes.revisar", return_value=[]),
        ]
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        self.servicios = mock.patch.object(vg, "vigilar_servicios").start()
        self.splash = mock.patch.object(vg, "vigilar_splash").start()
        self.pasada = mock.patch("gestor_modelos.actualizaciones_elemento.quizas_actualizar", return_value=False).start()
        self.addCleanup(mock.patch.stopall)

    def _cargar_json(self, ruta, defecto):
        try:
            return json.load(open(ruta, encoding="utf-8"))
        except (OSError, ValueError):
            return {"catalogo": True} if ruta == self.vg.mc.CATALOGO else defecto

    def test_un_disco_sin_conectar_en_una_red_nueva_dice_que_hacer(self):
        vg, carpeta = self.vg, os.path.join(self.dir, "red")
        os.mkdir(carpeta)
        ident, otro = "red:smbfs://192.0.2.10/datos", "red:smbfs://192.0.2.10/copias"
        config = {"version": 1, "troncal": {"uuid": ident, "ruta": "/Volumes/Datos"},
                  "adicionales": [{"volumen": {"uuid": otro, "ruta": "/Volumes/Copias"}}]}
        est = {}
        with mock.patch.dict(os.environ, {"BRIDA_RED_ESTADO": carpeta}), \
                mock.patch("gestor_modelos.almacenamiento_config.cargar", lambda *_a: config):
            for situaciones, avisados, troncal in ((("otra_red", "montado"), ["Datos"], True),
                                                   (("montado", "otra_red"), ["Copias"], False),
                                                   (("montado", "sin_respuesta"), [], False)):
                with open(f"{carpeta}/estado.json", "w", encoding="utf-8") as f:
                    json.dump({"volumenes": {i: {"situacion": s} for i, s in zip((ident, otro), situaciones)}}, f)
                with self.subTest(situaciones):
                    self.assertEqual(vg.avisar_redes_nuevas(est), troncal)
                    textos = [a["texto"] for a in est.get("avisos", {}).values()]
                    self.assertEqual(len(textos), len(avisados))
                    for nombre, texto in zip(avisados, textos):
                        self.assertIn(f"«{nombre}»", texto)
                        self.assertIn("una vez desde el Finder", texto)

    def test_la_pasada_avisa_de_la_red_nueva_en_lugar_de_que_el_disco_no_esta(self):
        carpeta, ident = os.path.join(self.dir, "red"), BRIDA["troncal"]["uuid"]
        os.mkdir(carpeta)
        with open(f"{carpeta}/estado.json", "w", encoding="utf-8") as f:
            json.dump({"volumenes": {ident: {"situacion": "otra_red"}}}, f)
        with mock.patch.dict(os.environ, {"BRIDA_RED_ESTADO": carpeta}), \
                mock.patch.object(almacenamiento_config, "cargar", return_value=BRIDA), \
                mock.patch.object(almacenamiento_config, "estado_troncal", return_value=_estado("no_conectado")):
            self.vg.vigilar()
        avisos = self._avisos()
        self.assertIn("una vez desde el Finder", avisos[self.vg.AVISO_RED + ident]["texto"])
        self.assertNotIn("almacenamiento", avisos)

    def _disco(self):
        datos = json.load(open(os.path.join(self.dir, "disco.json"), encoding="utf-8"))
        datos.pop("fecha", None)
        return datos

    def _avisos(self):
        return json.load(open(os.path.join(self.dir, "vigilante.json"), encoding="utf-8")).get("avisos") or {}

    def test_el_aviso_guardado_con_el_nombre_anterior_no_se_duplica_ni_pierde_su_fecha(self):
        from gestor_modelos import identidad
        anterior = identidad.anterior("almacenamiento")
        caido = {"estado": "no_montado"}
        est = {"avisos": {anterior: {"texto": "x", "desde": 1000.0}}}
        self.vg.aplicar_troncal(est, caido, "Datos")
        self.assertEqual(list(est["avisos"]), ["almacenamiento"])
        self.assertEqual(est["avisos"]["almacenamiento"]["desde"], 1000.0)
        est["avisos"][anterior] = {"texto": "x"}
        self.vg.aplicar_troncal(est, {"estado": "conectado"}, "Datos")
        self.assertEqual(est["avisos"], {})

    def test_sin_troncal_ni_volumen_sigue_y_no_avisa(self):
        with open(os.path.join(self.dir, "vigilante.json"), "w", encoding="utf-8") as f:
            json.dump({"avisos": {"almacenamiento": {"texto": "DiscoTrabajo no está montado: los modelos no se pueden cargar"}}}, f)
        with mock.patch.object(almacenamiento_config, "cargar", return_value={}), \
             mock.patch("gestor_modelos.inventario_almacenamientos.recoger",
                        return_value={"version": 1, "almacenamientos": [], "modelos": {}, "motores": {}}):
            self.vg.vigilar()
        self.servicios.assert_called_once()
        self.splash.assert_called_once()
        self.pasada.assert_called_once_with(True)   # en reposo se pide la pasada programada de elementos y motores
        self.assertNotIn("almacenamiento", self._avisos())   # el aviso falso heredado se retira
        for nombre in ("versiones.json", "disco.json", "almacenamientos.json"):
            self.assertTrue(os.path.isfile(os.path.join(self.dir, nombre)), nombre)
        disco = json.load(open(os.path.join(self.dir, "disco.json"), encoding="utf-8"))
        self.assertEqual((disco["nombre"], disco["conectado"]), 
                         (almacenamiento_config.nombre_del_disco_del_mac(), True))
        self.assertGreater(disco["total_gib"], 0)

    def test_el_almacen_del_disco_del_mac_lleva_el_nombre_del_disco(self):
        almacen = os.path.join(self.dir, "Brida", "AI")
        os.makedirs(almacen)
        with mock.patch.object(self.vg.rutas, "NVME", almacen):
            disco = self.vg.datos_disco(None, "", None)
        self.assertEqual((disco["nombre"], disco["conectado"]),
                         (almacenamiento_config.nombre_del_disco_del_mac(), True))

    def test_las_versiones_salen_de_la_carpeta_de_motores_elegida(self):
        motores = os.path.join(self.dir, "motores")
        os.makedirs(os.path.join(motores, "splash", "1.2.3"))
        os.makedirs(os.path.join(motores, "splash", "1.2.4"))   # descargada, pero no es la que se usa
        os.symlink("1.2.3", os.path.join(motores, "splash", "actual"))
        os.makedirs(os.path.join(motores, "omlx-0.9.1"))
        os.symlink("omlx-0.9.1", os.path.join(motores, "omlx"))
        with mock.patch.object(self.vg.rutas, "RUNTIMES_DEDICADOS", motores), \
             mock.patch.object(self.vg, "H", os.path.join(self.dir, "casa")):
            versiones = self.vg.versiones()
        self.assertEqual((versiones["splash"], versiones["omlx"]), ("1.2.3", "0.9.1"))

    def test_troncal_configurado_y_desconectado_avisa_con_su_nombre(self):
        with mock.patch.object(almacenamiento_config, "cargar", return_value=BRIDA), \
             mock.patch.object(almacenamiento_config, "estado_troncal", return_value=_estado("no_conectado")), \
             mock.patch("gestor_modelos.inventario_almacenamientos.recoger",
                        return_value={"version": 1, "almacenamientos": [], "modelos": {}, "motores": {}}):
            self.vg.vigilar()
        self.servicios.assert_called_once()
        self.assertEqual(self._avisos()["almacenamiento"]["texto"],
                         "DatosPrueba no está conectado: lo guardado allí no está disponible")
        # Sin cifras de otro disco bajo el nombre del troncal.
        self.assertEqual(self._disco(), {"conectado": False, "nombre": "DatosPrueba"})

    def test_troncal_montado_sin_verificar_dice_la_verdad(self):
        with mock.patch.object(almacenamiento_config, "cargar", return_value=BRIDA), \
             mock.patch.object(almacenamiento_config, "estado_troncal",
                               return_value=_estado("sin_verificar", motivo="el volumen es de solo lectura")), \
             mock.patch("gestor_modelos.inventario_almacenamientos.recoger",
                        return_value={"version": 1, "almacenamientos": [], "modelos": {}, "motores": {}}):
            self.vg.vigilar()
        self.assertEqual(self._avisos()["almacenamiento"]["texto"],
                         "DatosPrueba está conectado pero no se pudo verificar: el volumen es de solo lectura")
        self.assertEqual(self._disco(), {"conectado": False, "nombre": "DatosPrueba"})

    def test_almacenamiento_colgado_no_congela_la_pasada(self):
        import threading
        liberar = threading.Event()
        self.addCleanup(liberar.set)
        # El hilo colgado queda registrado para no lanzar otro en las pasadas siguientes; el módulo se comparte con
        # las demás pruebas, así que el registro se vacía al acabar (tras soltar el hilo).
        self.addCleanup(self.vg._COLGADOS.clear)
        with mock.patch.object(self.vg, "PLAZO_ALMACENAMIENTO_S", 0.3), \
             mock.patch.object(almacenamiento_config, "cargar", return_value={}), \
             mock.patch("gestor_modelos.inventario_almacenamientos.recoger", side_effect=lambda _c: liberar.wait(30)):
            self.vg.vigilar()
        self.servicios.assert_called_once()
        self.splash.assert_called_once()
        self.assertIn("ultima", json.load(open(os.path.join(self.dir, "vigilante.json"), encoding="utf-8")))
        self.assertTrue(any("no terminó" in str(c) for c in self.vg.log.call_args_list))

    def test_cache_hf_inaccesible_vacia_detectados(self):
        with open(os.path.join(self.dir, "detectados.json"), "w", encoding="utf-8") as f:
            json.dump([{"repo": "org/viejo"}], f)
        # La caché de HF se simula en un montaje que no responde: el ayudante acotado no puede listarla. Sin esto,
        # la prueba dependía de si el volumen de datos de la máquina estaba montado: con él, la caché es accesible
        # y la lista reciente se conserva.
        escandir_real = rutas.scandir_nombres_acotado
        consultadas = []

        def escandir(ruta, *args, **kwargs):
            if str(ruta) == self.vg.HUB:
                consultadas.append(str(ruta))
                return [], rutas.LENTO
            return escandir_real(ruta, *args, **kwargs)

        with mock.patch.object(almacenamiento_config, "cargar", return_value={}), \
             mock.patch.object(rutas, "scandir_nombres_acotado", side_effect=escandir), \
             mock.patch("gestor_modelos.inventario_almacenamientos.recoger",
                        return_value={"version": 1, "almacenamientos": [], "modelos": {}, "motores": {}}):
            self.vg.vigilar()
        self.assertIn(self.vg.HUB, consultadas)
        self.assertEqual(json.load(open(os.path.join(self.dir, "detectados.json"), encoding="utf-8")), [])

    def test_troncal_conectado_da_su_espacio_en_disco_json_y_sin_aviso(self):
        inventario = {"version": 1, "almacenamientos": [{"nombre": "DatosPrueba", "papeles": ["troncal"]}],
                      "modelos": {}, "motores": {}}
        with mock.patch.object(almacenamiento_config, "cargar", return_value=BRIDA), \
             mock.patch.object(almacenamiento_config, "estado_troncal",
                               return_value=_estado("conectado", raiz=self.dir)), \
             mock.patch("gestor_modelos.inventario_almacenamientos.recoger", return_value=inventario):
            self.vg.vigilar()
        self.assertNotIn("almacenamiento", self._avisos())
        disco = json.load(open(os.path.join(self.dir, "disco.json"), encoding="utf-8"))
        self.assertEqual((disco["nombre"], disco["conectado"]), ("DatosPrueba", True))
        self.assertGreater(disco["total_gib"], 0)

    def test_si_falla_el_inventario_la_pasada_sigue(self):
        with mock.patch.object(almacenamiento_config, "cargar", return_value={}), \
             mock.patch("gestor_modelos.inventario_almacenamientos.recoger", side_effect=OSError("colgado")):
            self.vg.vigilar()
        self.servicios.assert_called_once()
        self.splash.assert_called_once()
        self.assertTrue(os.path.isfile(os.path.join(self.dir, "disco.json")))
        self.assertTrue(any("almacenamientos" in str(c) for c in self.vg.log.call_args_list))


if __name__ == "__main__":
    unittest.main()
