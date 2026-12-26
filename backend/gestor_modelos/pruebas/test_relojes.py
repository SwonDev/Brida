"""Una marca escrita con el reloj adelantado no deja nada esperando a que la hora la alcance.

Cada puerta se mira tres veces: con la marca de hace un momento espera, con la vieja sigue y con la del futuro también sigue."""
import importlib.machinery
import importlib.util
import json
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import (actualizaciones_elemento, fallback_hardware, limpieza_motores, mantenedores, motores_genericos,
                            motores_integrados, pruebas_pesadas, rutas, splash_automatico, tamano_real, util)

AHORA = 1_800_000_000.0
DIA = 86400.0
MARCAS = ((AHORA - 1, False), (AHORA - 400 * DIA, True), (AHORA + 2 * DIA, True))
BIN = Path(__file__).resolve().parents[2] / "bin"


class Alcanzado(Exception):
    """La puerta dejó pasar."""


def orden(nombre: str):
    cargador = importlib.machinery.SourceFileLoader(nombre.replace("-", "_") + "_relojes", str(BIN / nombre))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


class TestReciente(unittest.TestCase):
    def test_solo_lo_de_hace_menos_del_plazo(self):
        for marca, esperado in ((AHORA, True), (AHORA - 59, True), (AHORA - 60, False), (0, False), (None, False),
                                (str(AHORA - 1), True), (AHORA + 2, True), (AHORA + 6, False), (AHORA + DIA, False)):
            with self.subTest(marca=marca):
                self.assertIs(util.reciente(marca, 60, AHORA), esperado)
        self.assertTrue(util.reciente(time.time(), 60))
        with self.assertRaises(ValueError):
            util.reciente("ayer", 60)


class TestPuertas(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory(dir=rutas.PRUEBA)
        self.addCleanup(carpeta.cleanup)
        self.carpeta = carpeta.name
        os.makedirs(rutas.ESTADO, exist_ok=True)

    def archivo(self, nombre: str, datos) -> str:
        ruta = os.path.join(self.carpeta, nombre)
        Path(ruta).write_text(datos if isinstance(datos, str) else json.dumps(datos), encoding="utf-8")
        return ruta

    def mira(self, sigue, marcas=MARCAS) -> None:
        for marca, esperado in marcas:
            with self.subTest(marca=marca - AHORA):
                self.assertIs(bool(sigue(marca)), esperado)

    def test_novedades_de_splash(self):
        def sigue(marca):
            cache = {"comprobado": marca, "releases": [], "issue": {}, "version_desde_cierre": None, "comentarios_disponibles": True}
            with mock.patch.object(splash_automatico, "GITHUB_CACHE", self.archivo("splash.json", cache)):
                try:
                    splash_automatico.publicadas(consultar=mock.Mock(side_effect=Alcanzado), ahora=AHORA)
                except Alcanzado:
                    return True
        self.mira(sigue)

    def test_motores_y_piezas_con_mantenedor_propio(self):
        def sigue(atender, nombre, marca, **extra):
            col = {"version_mantenida": lambda i: "1", "links_runtime": lambda n: {"actual": "1"}}
            with mock.patch.object(mantenedores, "mirado", lambda *a: marca):
                try:
                    atender(nombre, col=col, politica=mock.Mock(side_effect=Alcanzado), ahora=AHORA, **extra)
                except Alcanzado:
                    return True
        with mock.patch.object(mantenedores, "_freno", side_effect=Alcanzado):
            self.mira(lambda m: sigue(mantenedores.atender_motor, next(iter(mantenedores.MOTORES)), m))
        self.mira(lambda m: sigue(mantenedores.atender_pieza, "node", m, aplicar=None))

    def test_motores_que_se_actualizan_por_fuera(self):
        def sigue(marca):
            fuente = mock.Mock(return_value={"publicada": "2"})
            clave = actualizaciones_elemento._clave("motor", "x")
            reg = {"comprobado": {clave: {"consultado": marca, "publicada": "1"}}}
            actualizaciones_elemento._comprobar_externo(reg, {"fuente_externa": fuente}, "x", {}, "1", {"canal": "estable"}, AHORA, [])
            return fuente.called
        self.mira(sigue)

    def test_la_pasada_de_actualizaciones(self):
        def sigue(campo, marca):
            reg = {"pasada_completa": AHORA - 1, "pasada_motores": AHORA - 1, campo: marca}
            with mock.patch.object(actualizaciones_elemento, "_leer", lambda: dict(reg)), \
                    mock.patch.object(actualizaciones_elemento, "_guardar"), \
                    mock.patch.object(actualizaciones_elemento, "_momento_arranque", lambda: 1.0), \
                    mock.patch.object(actualizaciones_elemento, "_lanzar_pasada") as lanzar:
                actualizaciones_elemento.quizas_actualizar(True, ahora=AHORA, lanzar=lambda *a, **k: None)
                return lanzar.called
        for campo in ("pasada_completa", "pasada_motores"):
            with self.subTest(campo=campo):
                self.mira(lambda m, c=campo: sigue(c, m))

    def test_motores_nuevos_que_se_integran_solos(self):
        def sigue(marca):
            archivo = os.path.join(self.carpeta, "integrados.json")
            self.archivo("integrados.json.pasada", {"ts": marca})
            with mock.patch.object(motores_genericos, "ARCHIVO", archivo), \
                    mock.patch.object(motores_genericos, "leer", lambda: {"automatica": True, "motores": {}}), \
                    mock.patch.object(motores_integrados, "_lanzar"):
                return motores_integrados.quizas_integrar(True, ahora=AHORA)
        self.mira(sigue)

    def test_pruebas_pesadas_y_su_registro(self):
        def elige(marca):
            with mock.patch.object(pruebas_pesadas, "_hecho", lambda *a: {"estado": "fallido", "intentos": 1, "ultimo": marca}):
                return pruebas_pesadas.elegir({}, AHORA, {"caso": {}})
        self.mira(elige)

        def anota(marca):
            with mock.patch.object(pruebas_pesadas, "INTENTOS", self.archivo("intentos.json", {"motivo": "x", "fecha": marca})):
                return not pruebas_pesadas._repetido("x", AHORA)
        self.mira(anota)

    def test_el_tamano_de_los_motores(self):
        pieza = self.archivo("pieza", "x")
        info = os.lstat(pieza)
        ahora = time.time()

        def sigue(marca):
            datos = {"m": {"firma": [[pieza, info.st_ino, info.st_mtime_ns]], "ts": marca - AHORA + ahora, "bytes": 7}}
            with mock.patch.object(limpieza_motores, "TAMANOS", self.archivo("tamanos.json", datos)), \
                    mock.patch.object(tamano_real, "liberable", return_value=9) as medir:
                limpieza_motores._medido("m", [pieza])
                return medir.called
        self.mira(sigue)

    def test_un_motor_caido_se_vuelve_a_encender(self):
        """El último reinicio en el futuro no deja el modelo apagado hasta que la hora lo alcance."""
        self.mira(lambda m: fallback_hardware.decidir_reparacion(
            {"motor": "m", "origen": "auto", "reinicios": [m]}, AHORA)["accion"] == "reiniciar")


if __name__ == "__main__":
    unittest.main()
