# portabilidad: fixture sintético — catálogo, instancia y procesos inventados; no se carga ningún modelo
"""La app y la barra se enteran de que un modelo ya responde o ya no está por la marca `refresco-panel`, sin sondear."""

from __future__ import annotations

import os
import subprocess
import sys
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))

from gestor_modelos import rutas, util  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

IDENT = "demo"


def _cargar(orden: str):
    cargador = SourceFileLoader(orden.replace("-", "_") + "_aviso", str(entorno.binario_repositorio(orden)))
    modulo = module_from_spec(spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


class TestAvisoDeCambioDeModelo(unittest.TestCase):
    def setUp(self):
        self.marca = rutas.estado("refresco-panel")
        self.olvidar()
        self.addCleanup(self.olvidar)

    def olvidar(self):
        if os.path.exists(self.marca):
            os.unlink(self.marca)

    def origen(self) -> str | None:
        return (util.leer_json(self.marca, {}) or {}).get("origen")

    def parchear(self, objeto, **valores):
        for nombre, valor in valores.items():
            parche = parches_motores.parchear(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)


class TestInstancia(TestAvisoDeCambioDeModelo):
    def setUp(self):
        super().setUp()
        self.srv = _cargar("mcode-servidor")
        self.gestor = self.srv.gestor
        self.gestor.catalogo = {IDENT: {"motor": "llamacpp"}}
        self.vivo = False
        self.parchear(self.gestor, refrescar_catalogo=lambda *a, **k: None, _hacer_sitio=lambda *_: None,
                      backend_vivo=lambda: self.vivo, salud_backend=lambda *a, **k: self.vivo)
        self.enterContext(entorno.sustituir_en_modulos(self.srv, "esperar_apps_que_liberan", lambda *a, **k: None))

    def test_avisa_cuando_el_modelo_ya_responde_y_no_antes(self):
        visto = []

        def cargar(ident, _respaldo, _turno):
            visto.append(self.origen())
            self.gestor.backend_modelo = ident
            return True, "arrancado"

        self.parchear(self.gestor, _asegurar_backend=cargar)
        self.assertTrue(self.gestor.asegurar_backend(IDENT)[0])
        self.assertEqual((visto, self.origen()), ([None], "modelo-cargado"))

    def test_avisa_tambien_si_no_pudo_cargarlo(self):
        self.parchear(self.gestor, _asegurar_backend=lambda *_: (False, "no cabe"))
        self.gestor.asegurar_backend(IDENT)
        self.assertEqual(self.origen(), "modelo-no-cargado")

    def test_servir_el_que_ya_estaba_no_avisa(self):
        self.vivo, self.gestor.backend_modelo = True, IDENT
        self.assertEqual(self.gestor.asegurar_backend(IDENT), (True, "ya estaba"))
        self.assertIsNone(self.origen())

    def test_avisa_al_descargarlo(self):
        motor = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(motor.wait)
        self.addCleanup(motor.kill)
        self.gestor.backend_pid, self.gestor.backend_modelo = motor.pid, IDENT
        self.gestor.parar_backend()
        self.assertEqual((self.gestor.backend_modelo, self.origen()), (None, "modelo-descargado"))


class TestServicioPropio(TestAvisoDeCambioDeModelo):
    def setUp(self):
        super().setUp()
        self.control = _cargar("modelos-control")

    def test_avisa_al_encenderlo_y_al_apagarlo(self):
        spec = {"propio": True, "puerto": 18099, "servicio": "ai.prueba.demo"}
        self.parchear(self.control, catalogo=lambda: {IDENT: spec}, servicio_activo=lambda _: True,
                      calentar=lambda *_: None, _parar_servicio=lambda *_: True)
        self.control.cargar(IDENT)
        self.assertEqual(self.origen(), "modelo-cargado")
        self.control.parar_servicio("ai.prueba.demo", 18099)
        self.assertEqual(self.origen(), "modelo-descargado")


if __name__ == "__main__":
    unittest.main()
