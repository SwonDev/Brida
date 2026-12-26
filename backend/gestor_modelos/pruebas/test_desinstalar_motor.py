# portabilidad: fixture sintético — motores, modelos y procesos inventados dentro del aislamiento de pruebas
"""Desinstalar un motor y volver a instalarlo. Todo ocurre con motores y modelos simulados en un HOME aislado."""

from __future__ import annotations

import contextlib
import errno
import io
import json
import os
import re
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
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _origen  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

GB = 1000 ** 3
MODULO = "gestor_modelos.pruebas.test_desinstalar_motor"


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="gestor-desinstalar-", dir=rutas.NVME_PRUEBAS)
        os.makedirs(nvme := os.path.join(raiz, "nvme"))
        try:
            r = subprocess.run([sys.executable, "-m", "unittest", MODULO, "-v"],
                               cwd=LIB, capture_output=True, text=True,
                               env={**os.environ, "GESTOR_PRUEBA": raiz, "GESTOR_TEST_INTERNO": "1",
                                    "GESTOR_PRUEBA_RAIZ": nvme, "BRIDA_IDIOMA_ORDEN": "es", "PYTHONDONTWRITEBYTECODE": "1"})
        finally:
            shutil.rmtree(raiz, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-2500:] + r.stderr[-5000:])
        self.assertGreater(int((re.search(r"^Ran (\d+) tests?", r.stderr, re.M) or [0, 0])[1]), 1)


def _escribir(ruta: str, tamano: int = 0, texto: str | None = None, ejecutable: bool = False) -> str:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "wb") as f:
        f.write(texto.encode() if texto is not None else b"x" * tamano)
    if ejecutable:
        os.chmod(ruta, 0o755)
    return ruta


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos.pruebas import _sin_procesos
        _sin_procesos.poner(self)
        from gestor_modelos import (conversaciones_disco, desinstalar_motor, limpieza, limpieza_motores, motores,
                                    motores_desinstalados, util)
        self.assertTrue(rutas.aislado())
        self.m, self.d, self.des, self.util = motores, motores_desinstalados, desinstalar_motor, util
        self.conv, self.lm, self.limpieza = conversaciones_disco, limpieza_motores, limpieza
        self.raiz = tempfile.mkdtemp(prefix="caso-", suffix=".noindex", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.runtimes, self.nvme = os.path.join(self.raiz, "runtimes"), os.path.join(self.raiz, "datos")
        for carpeta in (self.runtimes, self.nvme):
            os.makedirs(carpeta)
        self.procesos, self.sincronizaciones, self.fallo_disco = "", 0, 0
        en = lambda nombre: os.path.join(self.raiz, nombre)
        self.registro = {
            "rapido": {"nombre": "Rápido", "tipo": "chat", "gestion": "registro", "formatos": ["gguf"], "binario": "bin/rapido",
                       "origen": {"tipo": "github-release", "repo": "o/rapido", "asset": "r.zip"}},
            "lento": {"nombre": "Lento", "tipo": "chat", "gestion": "registro", "formatos": ["gguf"], "binario": "bin/lento",
                      "origen": {"tipo": "github-release", "repo": "o/lento", "asset": "l.zip"}},
            "pintor": {"nombre": "Pintor", "tipo": "imagen", "gestion": "registro", "formatos": [], "binario": "bin/pintor",
                       "origen": {"tipo": "github-release", "repo": "o/pintor", "asset": "p.zip"}},
            "ajeno": {"nombre": "Ajeno", "tipo": "embeddings", "gestion": "servicio", "binario": en("ajeno/bin")},
        }
        parches = [(motores, "REGISTRO", _escribir(en("motores.json"), texto=json.dumps(self.registro))),
                   (motores, "INSTALADOS", en("instalados.json")), (motores, "MALOS", en("malos.json")),
                   (motores, "MARCADOR_VETOS", en("vetos.marca")),
                   (motores_desinstalados, "ARCHIVO", en("desinstalados.json")),
                   (conversaciones_disco, "AJUSTES", en("conversaciones.json")),
                   (conversaciones_disco, "REPARTO", en("reparto.json")),
                   (conversaciones_disco, "HUELLAS", en("huellas.json")), (limpieza_motores, "TAMANOS", en("tamanos.json")),
                   (rutas, "RUNTIMES", self.runtimes), (rutas, "RUNTIMES_DEDICADOS", self.runtimes), (rutas, "NVME", self.nvme),
                   (rutas, "CATALOGO", en("catalogo.json")), (rutas, "OVERRIDES", en("overrides.json")),
                   (rutas, "OMLX_SSD_CACHE", en("omlx-ssd")), (rutas, "GENERACIONES", en("generaciones")),
                   (motores, "_listar_procesos", lambda: self.procesos),
                   (motores, "destino_runtime_disponible", lambda _i: True),
                   (rutas, "volumen_caido", lambda _r: None),
                   (desinstalar_motor, "_sincronizar", self._sincronizar)]
        for objeto, nombre, valor in parches:
            p = parches_motores.parchear(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        for ident in ("rapido", "lento", "pintor"):
            self.poner_motor(ident)
        pesos = _escribir(en("pesos.gguf"), 4096)
        self.catalogo({
            "doble": {"nombre": "Doble", "motor": "rapido", "motor_elegido": "rapido", "pesos": pesos, "contexto": 8192,
                      "motores": {m: {"motor": m, "ruta": pesos, "binario": os.path.join(self.runtimes, m, "actual/bin", m)}
                                  for m in ("rapido", "lento")}},
            "solo": {"nombre": "Solo", "motor": "rapido", "pesos": pesos, "contexto": 8192,
                     "binario": os.path.join(self.runtimes, "rapido/actual/bin/rapido")},
        })
        util.guardar_json(rutas.OVERRIDES, {"doble": {"contexto": 8192, "motor_elegido": "rapido", "origen_motor": "usuario"}})

    def _sincronizar(self):
        self.sincronizaciones += 1

    def catalogo(self, modelos: dict) -> None:
        self.util.guardar_json(rutas.CATALOGO, modelos)

    def tercero(self) -> None:
        """Otro motor instalado que también sirve al modelo `doble`."""
        self.registro["tercero"] = {**self.registro["lento"], "nombre": "Tercero", "binario": "bin/tercero"}
        _escribir(self.m.REGISTRO, texto=json.dumps(self.registro))
        self.poner_motor("tercero")
        catalogo = self.util.leer_json(rutas.CATALOGO, {})
        catalogo["doble"]["motores"]["tercero"] = {
            **catalogo["doble"]["motores"]["lento"], "motor": "tercero",
            "binario": os.path.join(self.runtimes, "tercero/actual/bin/tercero")}
        self.catalogo(catalogo)

    def elegir(self, motor: str, origen: str) -> None:
        """Un motor elegido para `doble`, también en el catálogo, como después de sincronizar."""
        datos = self.util.leer_json(rutas.OVERRIDES, {})
        datos["doble"].update(motor_elegido=motor, origen_motor=origen)
        self.util.guardar_json(rutas.OVERRIDES, datos)
        self.sincronizar_catalogo()

    def sincronizar_catalogo(self) -> None:
        catalogo = self.util.leer_json(rutas.CATALOGO, {})
        catalogo["doble"]["motor_elegido"] = self.override().get("motor_elegido") or "rapido"
        self.catalogo(catalogo)

    def elegido(self) -> tuple:
        return self.override().get("motor_elegido"), self.override().get("origen_motor")

    def poner_motor(self, ident: str, versiones=("1.0", "2.0")) -> str:
        base = os.path.join(self.runtimes, ident)
        for v in versiones:
            _escribir(os.path.join(base, v, "bin", ident), 200_000, ejecutable=True)
        for nombre, v in (("actual", versiones[-1]), ("anterior", versiones[0])):
            enlace = os.path.join(base, nombre)
            if os.path.lexists(enlace):
                os.unlink(enlace)
            os.symlink(v, enlace)
        _escribir(os.path.join(base, ".cache", "paquete.whl"), 300_000)
        os.utime(base, (1e9, 1e9))   # instalado hace años: con una fecha anterior, macOS cambia también la de creación
        inst = self.util.leer_json(self.m.INSTALADOS, {})
        inst[ident] = {"version": versiones[-1], "versiones": list(versiones)}
        self.util.guardar_json(self.m.INSTALADOS, inst)
        return base

    def override(self, modelo="doble") -> dict:
        return self.util.leer_json(rutas.OVERRIDES, {}).get(modelo) or {}


class TestDesinstalar(Base):
    def test_la_previa_dice_lo_que_se_libera_y_con_que_seguira_cada_modelo(self):
        p = self.des.preparar("rapido")
        self.assertEqual(p["estado"], "preparado", p)
        self.assertGreater(p["bytes"], 600_000)
        self.assertEqual({x["id"]: x["motor_despues"] for x in p["modelos"]}, {"doble": "lento", "solo": None})
        self.assertEqual(p["deja_de_poderse"], [])   # Lento también es de chat
        self.assertEqual(self.des.preparar("pintor")["deja_de_poderse"], ["imagen"])
        self.assertTrue(self.m.instalado("rapido"), "la previa no toca nada")

    def test_lo_que_brida_no_sabe_reinstalar_no_se_ofrece_y_dice_por_que(self):
        p = self.des.preparar("ajeno")
        self.assertEqual(p["error"]["codigo"], "no_desinstalable")
        self.assertIn("no lo instaló Brida", p["error"]["mensaje"])
        self.assertIn("lo necesita", self.des.motivo_no_desinstalable("rapido", {**self.registro["rapido"], "requerido": True}))

    def test_ciclo_entero_usar_desinstalar_pedir_reinstalar(self):
        base = os.path.join(self.runtimes, "rapido")
        ajeno = _escribir(os.path.join(base, "mis-notas", "nota.txt"), 10)
        self.util.guardar_json(self.m.MALOS, {"rapido": [{"version": "0.9", "motivo": "falló", "causa": "version"}]})
        antes = self.override()
        hecho = self.des.desinstalar("rapido")
        self.assertEqual(hecho["estado"], "desinstalado", hecho)
        self.assertEqual(sorted(os.listdir(base)), ["mis-notas"], "solo queda lo que no puso Brida")
        self.assertTrue(os.path.isfile(ajeno))
        self.assertFalse(self.m.instalado("rapido"))
        self.assertTrue(self.m.instalable("rapido"), "sigue ahí para volver a instalarlo")
        self.assertEqual((self.override()["motor_elegido"], self.override()["origen_motor"]), ("lento", "auto"))
        self.assertEqual(self.override()["contexto"], 8192, "los ajustes no se tocan")
        self.assertEqual(self.sincronizaciones, 1)
        self.assertEqual(self.util.leer_json(self.m.MALOS, {})["rapido"][0]["version"], "0.9", "los vetos se quedan")

        # Nada automático lo repone; la persona sí.
        with self.assertRaises(self.m.Desinstalado):
            self.m.instalar("rapido", lambda _b: ("ok", ""), {"version": "2.0", "asset": "r.zip"})
        self.assertIsNotNone(self.d.de("rapido"))
        self.poner_motor("rapido")
        self.des.al_instalar("rapido")
        self.assertIsNone(self.d.de("rapido"))
        self.assertEqual(self.override(), antes, "cada modelo vuelve al motor que tenía, con su origen")

    def test_si_la_persona_eligio_otro_motor_mientras_tanto_se_respeta(self):
        self.des.desinstalar("rapido")
        datos = self.util.leer_json(rutas.OVERRIDES, {})
        datos["doble"].update(motor_elegido="lento", origen_motor="usuario")
        self.util.guardar_json(rutas.OVERRIDES, datos)
        self.poner_motor("rapido")
        self.des.al_instalar("rapido")
        self.assertEqual(self.override()["motor_elegido"], "lento")

    def test_vuelve_al_suyo_aunque_le_quiten_tambien_el_sustituto(self):
        self.tercero()
        for origen in ("usuario", "auto"):
            for vuelta in (("rapido", "lento"), ("lento", "rapido")):
                with self.subTest(origen=origen, vuelta=vuelta):
                    self.elegir("rapido", origen)
                    for motor in ("rapido", "lento"):
                        self.des.desinstalar(motor)
                        self.sincronizar_catalogo()
                    self.assertEqual(self.elegido(), ("tercero", "auto"))
                    for motor in vuelta:
                        self.poner_motor(motor)
                        self.des.al_instalar(motor)
                    self.assertEqual(self.elegido(), ("rapido", origen))

    def test_si_la_persona_eligio_el_sustituto_y_luego_lo_quita_vuelve_al_sustituto(self):
        self.tercero()
        for vuelta in (("rapido", "lento"), ("lento", "rapido")):
            with self.subTest(vuelta):
                self.elegir("rapido", "usuario")
                self.des.desinstalar("rapido")
                self.elegir("lento", "usuario")
                self.des.desinstalar("lento")
                self.assertEqual(self.elegido(), ("tercero", "auto"))
                self.sincronizar_catalogo()
                for motor in vuelta:
                    self.poner_motor(motor)
                    self.des.al_instalar(motor)
                self.assertEqual(self.elegido(), ("lento", "usuario"), "su última elección")

    def test_un_motor_que_vuelve_sirve_tambien_a_los_modelos_de_los_que_siguen_quitados(self):
        """`doble` se queda sin ninguno: vuelve solo Lento y le sirve; cuando vuelve Rápido, vuelve a él."""
        def los_dos_a_la_vez():
            self.des.desinstalar("rapido", juntos=frozenset({"lento"}))
            self.des.desinstalar("lento", juntos=frozenset({"rapido"}))
            self.assertEqual(self.elegido(), ("rapido", "usuario"))
            self.poner_motor("lento")
            self.des.al_instalar("lento")

        def lento_espera_y_se_queda():
            self.procesos = f"{self.runtimes}/lento/actual/bin/lento\n"
            self.des.desinstalar("lento", lanzar=lambda: None)
            self.des.desinstalar("rapido")
            self.assertEqual(self.elegido(), ("rapido", "usuario"))
            self.des.cancelar("lento")
            self.procesos = ""

        def corte_antes_de_mirarlo():
            self.des.desinstalar("rapido", juntos=frozenset({"lento"}))
            self.des.desinstalar("lento", juntos=frozenset({"rapido"}))
            self.poner_motor("lento")
            with mock.patch.object(self.des, "_sincronizar", side_effect=KeyboardInterrupt), \
                    self.assertRaises(KeyboardInterrupt):
                self.des.al_instalar("lento")
            self.des.terminar_pendientes()

        for caso in (los_dos_a_la_vez, lento_espera_y_se_queda, corte_antes_de_mirarlo):
            with self.subTest(caso.__name__):
                caso()
                self.assertEqual(self.elegido(), ("lento", "auto"))
                self.assertFalse(self.d.por_sincronizar())
                self.sincronizar_catalogo()
                self.poner_motor("rapido")
                self.des.al_instalar("rapido")
                self.assertEqual(self.elegido(), ("rapido", "usuario"))
                self.sincronizar_catalogo()

    def test_con_el_catalogo_atrasado_no_se_mueve_lo_que_acaba_de_volver(self):
        self.des.desinstalar("rapido")
        self.sincronizar_catalogo()
        self.des.desinstalar("lento")   # se queda en Lento: ya no hay otro
        self.tercero()
        self.poner_motor("rapido")
        self.des.al_instalar("rapido")   # el catálogo todavía dice Lento, y Tercero también le serviría
        self.assertEqual(self.elegido(), ("rapido", "usuario"))

    def test_uno_instalado_por_primera_vez_sirve_a_los_que_se_quedaron_sin_motor(self):
        self.des.desinstalar("rapido", juntos=frozenset({"lento"}))
        self.des.desinstalar("lento", juntos=frozenset({"rapido"}))
        self.tercero()
        self.des.al_instalar("tercero")
        self.assertEqual(self.elegido(), ("tercero", "auto"))

    def test_vuelve_al_suyo_aunque_algo_automatico_lo_cambiara_entretanto(self):
        self.tercero()
        self.des.desinstalar("rapido")
        self.elegir("tercero", "auto")
        self.poner_motor("rapido")
        self.des.al_instalar("rapido")
        self.assertEqual(self.elegido(), ("rapido", "usuario"))

    def test_un_corte_al_volver_no_pierde_lo_que_eligio_la_persona(self):
        for cortada in ("_devolver_modelos", "_apartadas", "_sincronizar"):
            with self.subTest(cortada):
                self.des.desinstalar("rapido")
                self.poner_motor("rapido")
                with mock.patch.object(self.des, cortada, side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
                    self.des.al_instalar("rapido")
                self.sincronizaciones = 0
                self.des.terminar_pendientes()
                self.assertEqual((self.elegido(), self.sincronizaciones), (("rapido", "usuario"), 1))
                self.assertTrue(self.m.instalado("rapido"))
                self.assertIsNone(self.d.de("rapido"))

    def test_un_corte_al_dejarlo_instalado_no_acaba_quitandolo(self):
        self.procesos = f"{self.runtimes}/rapido/actual/bin/rapido\n"
        self.des.desinstalar("rapido", lanzar=lambda: None)
        with mock.patch.object(self.des, "_devolver_modelos", side_effect=KeyboardInterrupt), \
                self.assertRaises(KeyboardInterrupt):
            self.des.cancelar("rapido")
        self.procesos = ""
        self.des.terminar_pendientes()
        self.assertTrue(self.m.instalado("rapido"))
        self.assertEqual(self.elegido(), ("rapido", "usuario"))

    def test_un_corte_antes_de_sincronizar_se_retoma_sincronizando(self):
        with mock.patch.object(self.des, "_sincronizar", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            self.des.desinstalar("rapido")
        self.assertEqual((self.elegido(), self.sincronizaciones), (("lento", "auto"), 0))
        self.des.terminar_pendientes()
        self.assertEqual(self.sincronizaciones, 1)
        self.assertFalse(self.d.por_sincronizar())

    def test_volver_a_instalarlo_tras_un_corte_borra_lo_que_quedaba(self):
        from gestor_modelos import borrado_temporales
        base = self.con_conversaciones()
        with mock.patch.object(borrado_temporales, "borrar_arbol", side_effect=KeyboardInterrupt), \
                self.assertRaises(KeyboardInterrupt):
            self.des.desinstalar("rapido")
        self.poner_motor("rapido")
        self.des.al_instalar("rapido")
        restos = [n for c in (base, os.path.join(self.runtimes, "rapido")) for n in os.listdir(c) if n.startswith(".desinstalado")]
        self.assertEqual(restos, [])

    def durante_el_borrado(self, hacer) -> list[dict]:
        """Desinstala `rapido` y llama a `hacer` a mitad del borrado, como otro proceso. Devuelve lo que ve Actividad."""
        from gestor_modelos import borrado_temporales, operaciones
        real, hechas, actividad = borrado_temporales.borrar_arbol, [], []

        def borrar(ruta):
            if not hechas:
                hechas.append(1)
                hacer()
            real(ruta)
        with mock.patch.object(borrado_temporales, "borrar_arbol", borrar), \
                mock.patch.object(operaciones, "registrar_desinstalacion", lambda _i, fila: actividad.append(fila)):
            self.assertEqual(self.des.desinstalar("rapido")["estado"], "desinstalado")
        return actividad

    def test_si_el_vigilante_entra_mientras_se_borra_no_se_cuenta_dos_veces(self):
        self.assertEqual(len(self.durante_el_borrado(self.des.terminar_pendientes)), 1)
        self.assertEqual(self.d.de("rapido")["estado"], "desinstalado")

    def test_reinstalarlo_mientras_se_borra_no_lo_deja_marcado(self):
        def reinstalar():
            self.poner_motor("rapido")
            self.des.al_instalar("rapido")
        self.durante_el_borrado(reinstalar)
        self.assertIsNone(self.d.de("rapido"))
        self.assertTrue(self.m.instalado("rapido"))
        self.assertEqual(self.elegido(), ("rapido", "usuario"))

    def test_espera_si_otra_compilacion_esta_abierta_y_no_se_lleva_sus_conversaciones(self):
        comun = os.path.join(self.raiz, "kv-cache")
        propia, ajena = (_escribir(os.path.join(comun, n * 16, "bloque"), 1000) for n in "01")
        self.util.guardar_json(self.conv.HUELLAS, {"rapido": {"0" * 16: "/modelos/solo"}})
        with mock.patch.dict(self.conv.COMUNES, {"rapido": comun}):
            self.procesos = "/otra/compilacion/bin/rapido serve\n"
            self.assertEqual(self.des.desinstalar("rapido", lanzar=lambda: None)["estado"], "esperando")
            self.assertTrue(os.path.isfile(propia))
            self.procesos = ""
            self.assertEqual([x["estado"] for x in self.des.terminar_pendientes()], ["desinstalado"])
        self.assertEqual((os.path.exists(propia), os.path.exists(ajena)), (False, True))

    def test_una_compilacion_de_la_persona_en_su_carpeta_se_queda(self):
        base = os.path.join(self.runtimes, "rapido")
        propia = _escribir(os.path.join(base, "mi-compilacion", "bin", "rapido"), 10, ejecutable=True)
        actualizador = _escribir(os.path.join(base, "0.5", "ORIGEN.txt"), texto=_origen.texto(os.path.join(base, "0.5")))
        anotada = _escribir(os.path.join(base, "0.6", "ORIGEN.txt"), texto="rapido 0.6 con un parche propio")
        self.assertEqual(self.des.preparar("rapido")["se_queda"], ["0.6", "mi-compilacion"])
        self.des.desinstalar("rapido")
        self.assertTrue(os.path.isfile(propia) and os.path.isfile(anotada))
        self.assertFalse(os.path.exists(actualizador))

    def test_con_su_disco_desconectado_no_se_ofrece(self):
        with mock.patch.object(rutas, "volumen_caido", lambda _r: "/disco"):
            self.assertEqual(self.des.preparar("rapido")["error"]["codigo"], "almacenamiento")
            self.assertEqual(self.des.desinstalar("rapido")["estado"], "error")
        self.assertIsNone(self.d.de("rapido"))

    def test_en_uso_espera_a_quedar_libre_y_se_puede_cancelar(self):
        self.procesos = f"{self.runtimes}/rapido/actual/bin/rapido serve --port 1\n"
        lanzados = []
        r = self.des.desinstalar("rapido", lanzar=lambda: lanzados.append(1))
        self.assertEqual((r["estado"], len(lanzados)), ("esperando", 1))
        self.assertTrue(self.m.instalado("rapido"), "no se le quita a quien lo está usando")
        self.assertEqual(self.override()["motor_elegido"], "lento", "lo nuevo ya va al otro")
        self.des.terminar_pendientes()
        self.assertTrue(self.m.instalado("rapido"))
        self.assertEqual(self.des.cancelar("rapido")["estado"], "cancelado")
        self.assertEqual(self.override()["motor_elegido"], "rapido")
        self.des.desinstalar("rapido", lanzar=lambda: None)
        self.procesos = ""
        self.assertEqual([x["estado"] for x in self.des.terminar_pendientes()], ["desinstalado"])
        self.assertFalse(self.m.instalado("rapido"))

    def test_uno_que_espera_a_quitarse_no_sirve_de_sustituto(self):
        self.procesos = f"{self.runtimes}/lento/actual/bin/lento serve\n"
        self.assertEqual(self.des.desinstalar("lento", lanzar=lambda: None)["estado"], "esperando")
        previa = self.des.preparar("rapido")
        self.assertEqual({x["id"]: x["motor_despues"] for x in previa["modelos"]}, {"doble": None, "solo": None})
        self.assertIn("texto", previa["deja_de_poderse"])

    def test_sin_poder_mirar_los_procesos_se_da_por_usado(self):
        def falla():
            raise OSError("ps")
        with parches_motores.parchear(self.m, "_listar_procesos", falla):
            self.assertEqual(self.des.desinstalar("rapido", lanzar=lambda: None)["estado"], "esperando")

    def test_un_corte_a_mitad_se_retoma_desde_donde_estaba(self):
        from gestor_modelos import borrado_temporales
        real, llamadas = borrado_temporales.borrar_arbol, []

        def corta(ruta):
            llamadas.append(ruta)
            if len(llamadas) == 2:
                raise KeyboardInterrupt
            real(ruta)
        with mock.patch.object(borrado_temporales, "borrar_arbol", corta), self.assertRaises(KeyboardInterrupt):
            self.des.desinstalar("rapido")
        self.assertEqual(self.d.de("rapido")["estado"], "borrando")
        self.assertFalse(self.m.instalado("rapido"), "apartarlo es instantáneo: no queda a medias para nadie")
        with self.assertRaises(self.m.Desinstalado):
            self.m.instalar("rapido", lambda _b: ("ok", ""), {"version": "2.0", "asset": "r.zip"})
        self.assertEqual([x["estado"] for x in self.des.terminar_pendientes()], ["desinstalado"])
        self.assertEqual(os.listdir(os.path.join(self.runtimes, "rapido")), [])

    def con_conversaciones(self) -> str:
        """El motor `rapido` guarda conversaciones de dos modelos en una carpeta aparte de la suya."""
        base = os.path.join(self.nvme, "rapido-cache")
        for modelo in ("doble", "solo"):
            _escribir(os.path.join(base, modelo, "kv"), 50_000)
        filas = lambda _c=None: [{"motor": "rapido", "modelo": n, "ruta": os.path.join(base, n)}
                                 for n in sorted(os.listdir(base)) if not n.startswith(".")]
        parche = mock.patch.object(self.conv, "carpetas", filas)
        parche.start()
        self.addCleanup(parche.stop)
        return base

    def test_las_conversaciones_se_borran_de_verdad_tambien_tras_un_corte(self):
        from gestor_modelos import borrado_temporales
        base = self.con_conversaciones()
        with mock.patch.object(borrado_temporales, "borrar_arbol", side_effect=KeyboardInterrupt), \
                self.assertRaises(KeyboardInterrupt):
            self.des.desinstalar("rapido")
        self.assertEqual(len(os.listdir(base)), 2, "apartadas y sin borrar: ya no dicen de quién eran")
        self.assertEqual([x["estado"] for x in self.des.terminar_pendientes()], ["desinstalado"])
        self.assertEqual(os.listdir(base), [])
        self.assertIsNone(self.d.de("rapido").get("apartadas"))

    def test_con_el_disco_lleno_hace_sitio_con_la_cache_y_sigue(self):
        real, fallos = self.util.guardar_json, []

        def lleno(ruta, datos, modo=None):
            if ruta == self.d.ARCHIVO and not fallos:
                fallos.append(1)
                raise OSError(errno.ENOSPC, "sin espacio", ruta)
            return real(ruta, datos, modo)
        with mock.patch.object(self.util, "guardar_json", lleno):
            self.assertEqual(self.des.desinstalar("rapido")["estado"], "desinstalado")
        self.assertEqual(fallos, [1])

    def test_la_confirmacion_vale_solo_para_lo_que_se_vio(self):
        p = self.des.preparar("rapido")
        datos = {"version_contrato": 1, "motor": "rapido", "confirmacion": {"confirmado": True, "huella": "otra"}}
        self.assertEqual(self.des.confirmar(datos)["error"]["codigo"], "confirmacion")
        self.assertTrue(self.m.instalado("rapido"))
        with mock.patch("gestor_modelos.firmas.verificar", return_value={"codigo": "firma", "mensaje": "no"}) as firma:
            datos["confirmacion"]["huella"] = p["confirmacion"]["huella"]
            self.assertEqual(self.des.confirmar(datos)["error"]["codigo"], "firma")
        self.assertEqual(firma.call_args.kwargs["accion"], "motor.desinstalar")
        self.assertTrue(self.m.instalado("rapido"))

    def test_la_copia_que_puso_la_persona_fuera_se_queda_y_no_cuenta_como_instalado(self):
        fuera = _escribir(os.path.join(self.raiz, "herramientas/actual/bin/rapido"), 10, ejecutable=True)
        self.registro["rapido"]["binario_legado"] = fuera
        _escribir(self.m.REGISTRO, texto=json.dumps(self.registro))
        self.des.desinstalar("rapido")
        self.assertTrue(os.path.isfile(fuera))
        self.assertFalse(self.m.instalado("rapido"))
        self.assertIsNone(self.m.version_instalada("rapido"))


class TestNadaAutomaticoLoRepone(Base):
    """Cada vía que instala sola, con el motor desinstalado por la persona."""

    def setUp(self):
        super().setUp()
        self.des.desinstalar("rapido")

    def test_no_se_desea_ni_se_propone(self):
        from gestor_modelos import instalar_motor, motores_autoinstalar, motores_reconciliar
        inst = {"rapido": {"version": "2.0"}, "lento": {}}
        self.assertNotIn("rapido", motores_reconciliar.deseados(instalados=inst, politica={}))
        self.assertEqual([x["id"] for x in self.m.ausentes_necesarios(instalados=inst)], [])
        self.assertEqual(instalar_motor.propuesta("rapido")["error"]["codigo"], "motor_desinstalado")
        with self.assertRaises(self.m.Desinstalado):
            motores_autoinstalar.lanzar("rapido")
        datos = {"version_contrato": 1, "motor": "rapido", "estado": "preparado", "sha256_esperado": "a" * 64}
        datos["confirmacion"] = {"confirmado": True, "huella": instalar_motor.huella(datos)}
        self.assertEqual(instalar_motor.iniciar(datos, _firma_verificada=True)["error"]["codigo"], "motor_desinstalado")

    def test_reparar_el_autopiloto_y_la_puesta_en_marcha_lo_dejan(self):
        from gestor_modelos import aprovision_ejecutor, autopiloto, averias_motor, reparar_rutas
        self.assertFalse(averias_motor.reinstalable("rapido"))
        self.assertEqual(autopiloto.estado_origen("rapido")[0], "desinstalado")
        self.assertEqual(reparar_rutas._instalador_gestionado("rapido", None)["estado"], "no_gestionado")
        with mock.patch.object(aprovision_ejecutor.consentimiento, "leer", return_value={
                "generado": "2020-01-01T00:00:00+00:00", "motores": {"permitidos": ["rapido"]}}):
            with self.assertRaises(aprovision_ejecutor.Detenida) as e:
                aprovision_ejecutor._instalar_motor("rapido")
        self.assertEqual(e.exception.codigo, "motor_desinstalado")
        with mock.patch.object(aprovision_ejecutor.consentimiento, "leer", return_value={
                "generado": "2999-01-01T00:00:00+00:00", "motores": {"permitidos": ["rapido"]}}):
            self.assertTrue(aprovision_ejecutor._elegido_tras_desinstalar("rapido"), "un plan confirmado después sí lo pide")

    def test_los_actualizadores_se_frenan_salvo_que_lo_pida_la_persona(self):
        self.assertIn("lo desinstalaste", self.d.frenado("rapido", "Rápido"))
        self.assertIsNone(self.d.frenado("lento"))
        with mock.patch.dict(os.environ, {self.d.VARIABLE_PEDIDO: "rapido"}):
            self.assertIsNone(self.d.frenado("rapido"))
        # El proceso aparte lee el estado del aislamiento, no el de los parches. Sin salida a la red, por si no se frenara.
        self.util.guardar_json(rutas.estado("motores-desinstalados.json"), {"splash": {"estado": "desinstalado"}})
        self.addCleanup(os.unlink, rutas.estado("motores-desinstalados.json"))
        r = subprocess.run([rutas.orden_propia("splash-actualizar")], capture_output=True, text=True, timeout=60,
                           env={**os.environ, "GESTOR_LIB": LIB, "https_proxy": "http://127.0.0.1:1"})
        self.assertIn("lo desinstalaste", r.stdout, r.stderr[-500:])

    def test_con_la_lista_ilegible_lo_automatico_no_instala_lo_que_falta(self):
        _escribir(self.d.ARCHIVO, texto="{roto")
        shutil.rmtree(os.path.join(self.runtimes, "rapido"))
        with self.assertRaises(self.m.Desinstalado):
            self.m.exigir_no_desinstalado("rapido")
        self.m.exigir_no_desinstalado("lento")   # está instalado: se puede actualizar


class TestOptimizar(Base):
    def test_cada_linea_dice_que_es_que_se_pierde_y_nada_se_cuenta_dos_veces(self):
        filas = self.lm.elementos(set(self.lm.TIPOS), 30)
        por_tipo = {(e["tipo"], e.get("motor")): e for e in filas}
        self.assertIn(("motor", "rapido"), por_tipo)
        self.assertNotIn(("version_anterior_motor", "rapido"), por_tipo, "ya va dentro del motor")
        for e in filas:
            self.assertTrue(e["nombre"] and e["motivo"] and e["pierde"], e)
        rutas_ = [r for e in filas for r in e["_piezas"]]
        self.assertEqual(len(rutas_), len(set(rutas_)))
        self.assertIn("Solo", por_tipo[("motor", "rapido")]["pierde"])
        self.assertIn("Doble (Lento)", por_tipo[("motor", "rapido")]["pierde"], "dice con cuál seguirá")
        self.assertIn("imagen", por_tipo[("motor", "pintor")]["pierde"], "dice qué deja de poderse")

    def test_un_motor_usado_hace_poco_no_se_propone_pero_si_su_version_anterior(self):
        instalados = self.util.leer_json(self.m.INSTALADOS, {})
        instalados["rapido"]["versiones"] = ["2.0"]   # la anterior la dice su enlace aunque el registro no la tenga
        self.util.guardar_json(self.m.INSTALADOS, instalados)
        # Así queda la ficha de un motor tras actualizarse bien: la lista de lo que se puede liberar no puede caer por eso.
        self.util.guardar_json(rutas.estado("estado.json"), {"rapido": {"fallo": None}, "lento": None})
        _escribir(os.path.join(self.runtimes, "rapido", "mia", "bin", "rapido"), 10, ejecutable=True)
        with mock.patch.object(self.des, "ultimo_uso", lambda i, _c=None: 9e9 if i == "rapido" else None):
            filas = {(e["tipo"], e.get("motor")): e for e in self.lm.elementos(set(self.lm.TIPOS), 30)}
        self.assertNotIn(("motor", "rapido"), filas)
        vieja = filas[("version_anterior_motor", "rapido")]
        self.assertTrue(self.lm.borrar(vieja)[0])
        base = os.path.join(self.runtimes, "rapido")
        self.assertEqual((sorted(os.listdir(base)), self.m.instalado("rapido")), ([".cache", "2.0", "actual", "mia"], True))
        self.assertEqual(self.util.leer_json(self.m.INSTALADOS, {})["rapido"]["versiones"], ["2.0"])

    def ids(self, filas) -> set:
        return {e["motor"] for e in filas if e["tipo"] == "motor"}

    def test_no_se_propone_el_que_esta_en_marcha(self):
        self.assertEqual(self.ids(self.lm.elementos({"motor"}, 30)), {"rapido", "lento", "pintor"})
        self.procesos = f"{self.runtimes}/rapido/actual/bin/rapido serve\n"
        self.assertEqual(self.ids(self.lm.elementos({"motor"}, 30)), {"lento", "pintor"})

    def test_uno_recien_instalado_no_cuenta_como_sin_usar(self):
        nuevo = os.path.join(self.runtimes, "pintor")
        os.rename(nuevo, nuevo + ".antes")
        os.makedirs(nuevo)
        for nombre in os.listdir(nuevo + ".antes"):
            os.rename(os.path.join(nuevo + ".antes", nombre), os.path.join(nuevo, nombre))
        self.assertEqual(self.ids(self.lm.elementos({"motor"}, 30)), {"rapido", "lento"})
        # Su carpeta puede quedarse al quitarlo, con algo de la persona: al volver cuenta desde ese día.
        self.des.desinstalar("rapido")
        self.poner_motor("rapido")
        self.des.al_instalar("rapido")
        self.assertEqual(self.ids(self.lm.elementos({"motor"}, 30)), {"lento"})

    def test_el_uso_de_un_servicio_cuenta_para_el_motor_que_le_presta_el_programa(self):
        from gestor_modelos import retencion
        self.registro["inquilino"] = {"nombre": "Inquilino", "tipo": "embeddings", "gestion": "servicio",
                                      "binario": os.path.join(self.runtimes, "pintor/actual/bin/pintor")}
        _escribir(self.m.REGISTRO, texto=json.dumps(self.registro))
        catalogo = {**self.util.leer_json(rutas.CATALOGO, {}), "vector": {"motor": "inquilino"}}
        self.catalogo(catalogo)
        with mock.patch.object(retencion, "ultimo_uso", lambda mid: 7 if mid == "vector" else None):
            self.assertEqual((self.des.ultimo_uso("pintor"), self.des.ultimo_uso("lento")), (7, None))

    def con_limpieza(self) -> dict:
        """Lo que hace falta para preparar y ejecutar una limpieza que solo ve los motores del caso."""
        for parche in (mock.patch.object(self.limpieza, "raiz", lambda: self.nvme),
                       mock.patch.object(self.limpieza, "_papelera", lambda _c: None),
                       mock.patch("gestor_modelos.firmas.verificar", return_value=None),
                       mock.patch.object(rutas, "exigir_nvme")):
            parche.start()
            self.addCleanup(parche.stop)
        return {"propuesta": lambda: [], "sin_uso": lambda _d: [], "anteriores": lambda: [], "duplicados": lambda: [],
                "textos": [], "descarga_viva": lambda: False, "protegidos": set()}

    def test_al_quitar_varios_a_la_vez_ninguno_cuenta_como_sustituto_de_otro(self):
        kw = self.con_limpieza()
        # Uno usa Rápido y el otro Lento: con cualquier orden de borrado, el primero en irse tendría aún el del otro.
        catalogo = self.util.leer_json(rutas.CATALOGO, {})
        self.catalogo({**catalogo, "espejo": {**catalogo["doble"], "nombre": "Espejo", "motor": "lento", "motor_elegido": "lento"}})
        self.util.guardar_json(rutas.OVERRIDES, {**self.util.leer_json(rutas.OVERRIDES, {}),
                                                 "espejo": {"motor_elegido": "lento", "origen_motor": "usuario"}})
        lista = {e["motor"]: e["id"] for e in self.limpieza.preparar({"version_contrato": 1}, **kw)["elementos"]}

        def preparar(*motores) -> dict:
            return self.limpieza.preparar({"version_contrato": 1, "seleccion": [lista[m] for m in motores]}, **kw)
        uno = preparar("rapido")
        self.assertIn("Doble (Lento)", uno["seleccion"]["elementos"][0]["pierde"])
        dos = preparar("rapido", "lento")
        pierde = {e["motor"]: e["pierde"] for e in dos["seleccion"]["elementos"]}
        self.assertNotIn("Doble (Lento)", pierde["rapido"])
        self.assertIn("Doble", pierde["rapido"])
        for texto in pierde.values():
            self.assertIn("texto", texto, "ninguno de los que se quedan sirve para chatear")
        datos = {"version_contrato": 1, "seleccion": dos["seleccion"]["ids"],
                 "confirmacion": {**dos["confirmacion"], "confirmado": True}}
        # Si mientras tanto aparece con qué seguir, lo confirmado ya no es lo que pasaría.
        catalogo = self.util.leer_json(rutas.CATALOGO, {})
        self.tercero()
        with mock.patch.object(self.des, "ultimo_uso", lambda i, _c=None: 9e9 if i == "tercero" else None):
            self.assertEqual(self.limpieza.ejecutar(datos, **kw)["error"]["codigo"], "confirmacion")
        self.catalogo(catalogo)
        shutil.rmtree(os.path.join(self.runtimes, "tercero"))
        self.assertEqual(len(self.limpieza.ejecutar(datos, **kw)["borrados"]), 2)
        self.assertEqual((self.override("doble")["motor_elegido"], self.override("espejo")["motor_elegido"]),
                         ("rapido", "lento"), "sin sustituto cada uno se queda con el suyo, no con otro que se va")

    def test_se_liberan_varias_cosas_de_una_vez_y_lo_liberado_se_mide(self):
        kw = self.con_limpieza()

        medidas = iter([10 * GB, 9 * GB])

        def ocupado(_elegidos):
            self.procesos = f"{self.runtimes}/pintor/actual/bin/pintor\n"   # alguien lo abre justo después de confirmar
            return next(medidas)
        with mock.patch.object(self.limpieza, "_ocupado", ocupado):
            p = self.limpieza.preparar({"version_contrato": 1}, **kw)
            ids = [e["id"] for e in p["elementos"] if e["ruta"].endswith(("/rapido", "/pintor"))]
            self.assertEqual({e["tipo"]: e["recuperable"] for e in p["elementos"]}, {
                "motor": "descarga"}, "un motor se vuelve a descargar")
            self.assertEqual(len(ids), 2, p["elementos"])
            datos = {"version_contrato": 1, "seleccion": ids}
            datos["confirmacion"] = {**self.limpieza.preparar(datos, **kw)["confirmacion"], "confirmado": True}
            with mock.patch.object(self.des, "_lanzar_espera"):
                r = self.limpieza.ejecutar(datos, **kw)
        self.assertEqual(r["estado"], "ok", r.get("error"))
        self.assertEqual((len(r["borrados"]), len(r["esperan"]), r["liberados"]), (1, 1, GB))
        self.assertEqual((r["borrados"][0]["nombre"], r["esperan"][0]["nombre"]), ("Rápido", "Pintor"))
        self.assertFalse(self.m.instalado("rapido"))
        self.assertTrue(self.m.instalado("pintor"), "está en uso: espera")


class TestVolverAInstalar(Base):
    def con_actualizador(self) -> str:
        """El motor `rapido` pasa a tener actualizador propio: apunta quién lo llamó y deja el motor puesto."""
        from gestor_modelos import instalar_motor
        orden = _escribir(os.path.join(self.raiz, "ordenes", "rapido-actualizar"), ejecutable=True, texto=(
            "#!/bin/sh\n" f'echo "$BRIDA_MOTOR_PEDIDO" > "{self.raiz}/pedido"\n' f'mkdir -p "{self.runtimes}/rapido" && cp -R "{self.raiz}/copia/." "{self.runtimes}/rapido"\n'))
        for parche in (mock.patch.dict(instalar_motor.MANTENEDORES, {"rapido": ("rapido-actualizar",)}),
                       mock.patch.dict(os.environ, {"GESTOR_BIN": os.path.dirname(orden)}),
                       parches_motores.parchear_motores('exigir_herramientas_apple')):
            parche.start()
            self.addCleanup(parche.stop)
        copia = os.path.join(self.raiz, "copia")
        shutil.copytree(os.path.join(self.runtimes, "rapido"), copia, symlinks=True)
        _origen.escribir(os.path.join(copia, os.readlink(os.path.join(copia, "actual"))), "rapido")
        return orden

    def test_el_que_tiene_actualizador_propio_se_propone_con_su_tamano_y_lo_pide_la_persona(self):
        from gestor_modelos import instalar_motor
        orden = self.con_actualizador()
        self.des.desinstalar("rapido")
        p = instalar_motor.propuesta("rapido", explicita=True)
        self.assertEqual(p["estado"], "preparado", p)
        self.assertGreater(p["bytes_instalado"], 600_000)
        self.assertIsNone(instalar_motor._revalidar_mantenedor(p)[1])
        instalar_motor._con_mantenedor("rapido", None, al_progreso=lambda _t: None)
        self.assertTrue(self.m.instalado("rapido"))
        self.assertEqual(Path(self.raiz, "pedido").read_text().strip(), "rapido", "sin esto el actualizador se frena")
        _escribir(orden, texto="#!/bin/sh\nexit 0\n")
        self.assertEqual(instalar_motor._revalidar_mantenedor(p)[1][0], "origen", "otro programa pide otra confirmación")

    def test_si_el_actualizador_no_lo_deja_puesto_lo_cuenta(self):
        from gestor_modelos import instalar_motor
        orden = self.con_actualizador()
        self.des.desinstalar("rapido")
        _escribir(orden, texto="#!/bin/sh\necho 'sin conexión' >&2\nexit 1\n")
        with self.assertRaisesRegex(self.m.SinMotor, "sin conexión"):
            instalar_motor._con_mantenedor("rapido", None, al_progreso=lambda _t: None)


    def test_ciclo_por_el_camino_de_la_app(self):
        """Quitarlo, que lo automático no lo ponga aunque firme, y que la persona sí."""
        from gestor_modelos import app_api, instalar_motor, trabajos
        self.con_actualizador()
        self.des.desinstalar("rapido")
        carpeta = os.path.join(self.raiz, "trabajos")
        with mock.patch.object(trabajos, "_dir_trabajos", lambda: carpeta), \
                mock.patch("gestor_modelos.firmas.verificar", return_value=None):
            p = instalar_motor.propuesta("rapido", explicita=True)
            p["confirmacion"] = {**(p.get("confirmacion") or {}), "confirmado": True, "huella": instalar_motor.huella(p)}

            def confirmar(**campos) -> dict:
                return app_api.despachar(["motor-instalar", "confirmar", "--json-stdin"],
                                         stdin=io.StringIO(json.dumps({**p, **campos})))
            self.assertEqual(confirmar(automatico=True)["error"]["codigo"], "motor_desinstalado")
            self.assertFalse(self.m.instalado("rapido"))
            hecho = confirmar()
        self.assertEqual(hecho["estado"], "completado", hecho)
        self.assertTrue(self.m.instalado("rapido"))
        self.assertIsNone(self.d.de("rapido"), "ya no cuenta como desinstalado")
        self.assertEqual(self.elegido(), ("rapido", "usuario"))


class TestModeloSinMotor(Base):
    def test_dice_que_instalar_y_no_intenta_arrancar(self):
        spec = self.util.leer_json(rutas.CATALOGO, {})["solo"]
        self.assertIsNone(self.d.motivo_de_modelo(spec))
        self.des.desinstalar("rapido")
        self.assertIn("Rápido", self.d.motivo_de_modelo(spec))
        respaldo = _escribir(os.path.join(self.raiz, "respaldo"), 1, ejecutable=True)
        self.assertIsNone(self.d.motivo_de_modelo({**spec, "respaldo": {"binario": respaldo}}), "tiene con qué funcionar")

    def test_sigue_en_el_catalogo_mientras_esten_sus_pesos(self):
        import importlib.machinery
        import importlib.util
        cargador = importlib.machinery.SourceFileLoader("mcode_catalogo_prueba", os.path.join(LIB, "bin", "mcode-catalogo"))
        modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(modulo)
        pesos = self.util.leer_json(rutas.CATALOGO, {})["solo"]["pesos"]
        anteriores = {"escaneado": {"motor": "rapido", "origen": "escaneo", "pesos": pesos},
                      "borrado": {"motor": "rapido", "origen": "escaneo", "pesos": pesos + ".no"},
                      "de-otro": {"motor": "lento", "origen": "escaneo", "pesos": pesos}}
        self.assertEqual(modulo.entradas_sin_motor(anteriores), {})
        self.des.desinstalar("rapido")
        self.assertEqual(list(modulo.entradas_sin_motor(anteriores)), ["escaneado"])

    def test_la_fila_de_motores_dice_si_se_puede_quitar_y_lo_que_ocupara(self):
        from gestor_modelos import estado_sistema

        def filas() -> dict:
            return {m["id"]: m for m in estado_sistema.motores()["motores"]}
        antes = filas()
        self.assertEqual((antes["rapido"]["desinstalable"], antes["rapido"]["desinstalado"]), (True, None))
        self.assertFalse(antes["ajeno"]["desinstalable"])
        self.des.desinstalar("rapido")
        fila = filas()["rapido"]
        self.assertEqual((fila["estado"], fila["version_instalada"], fila["instalable"]), ("no instalado", None, True))
        self.assertGreater(fila["desinstalado"]["bytes"], 600_000)
        self.assertEqual(fila["desinstalado"]["estado"], "desinstalado")

    def test_una_version_anterior_de_magnitude_en_uso_no_se_toca(self):
        from gestor_modelos import magnitude_runtime
        raiz = os.path.join(self.raiz, "magnitude")
        for v in ("1", "2"):
            _escribir(os.path.join(raiz, "cli", v, "ORIGEN.txt"), texto=_origen.texto(os.path.join(raiz, "cli", v)))
        os.symlink("2", os.path.join(raiz, "cli", "actual"))
        fila = {"nombre": "Magnitude", "gestion": "actualizador", "binario": "bin/m"}
        with mock.patch.object(magnitude_runtime, "raiz", lambda: raiz), \
                parches_motores.parchear(self.m, "registro", lambda: {"magnitude": fila}):
            viejas = self.lm._versiones_viejas("magnitude", fila)
            self.assertEqual([os.path.basename(v) for v in viejas], ["1"])
            self.procesos = f"{raiz}/cli/1/bin/m serve\n"
            with self.assertRaises(ValueError):
                self.lm.borrar({"tipo": "version_anterior_motor", "motor": "magnitude", "_piezas": viejas, "bytes": 1})
        self.assertTrue(os.path.isdir(viejas[0]))

    def test_no_sobra_el_motor_que_usa_la_ficha_de_un_modelo(self):
        """Una versión que ya no es la activa, o un motor compilado aparte que no está en el registro."""
        raiz = os.path.join(self.runtimes, "rapido")
        for v in ("0.1", "0.2"):
            _escribir(os.path.join(raiz, v, "bin", "rapido"), 1000, ejecutable=True)
            _escribir(os.path.join(raiz, v, "ORIGEN.txt"), texto=_origen.texto(os.path.join(raiz, v)))
        propio = _escribir(os.path.join(self.runtimes, "rapido-propio", "v1", "bin", "rapido"), 1000, ejecutable=True)
        os.symlink("v1", os.path.join(self.runtimes, "rapido-propio", "actual"))

        def sobran() -> list[str]:
            elementos = self.lm.elementos({"motor", "version_anterior_motor"}, 30)
            return sorted(os.path.relpath(p, self.runtimes) for e in elementos if e["motor"] == "rapido" for p in e["_piezas"])
        with mock.patch.object(self.des, "ultimo_uso", lambda *_a: 9e9):
            antes = sobran()
            self.assertTrue({"rapido/0.1", "rapido/0.2"} <= set(antes), antes)
            catalogo = self.util.leer_json(rutas.CATALOGO, {})
            catalogo["solo"]["binario"] = os.path.join(raiz, "0.2", "bin", "rapido")
            catalogo["propio"] = {"nombre": "Propio", "motor": "rapido",
                                  "binario": os.path.join(self.runtimes, "rapido-propio", "actual", "bin", "rapido")}
            self.catalogo(catalogo)
            self.assertEqual(sobran(), [r for r in antes if r != "rapido/0.2"])
        from gestor_modelos import almacenamiento
        with mock.patch.object(almacenamiento, "RAIZ", self.raiz):
            propuesta = almacenamiento.calcular()["propuesta_limpieza"]
        self.assertFalse([e for e in propuesta["elementos"] if str(e["ruta"]).startswith(os.path.join(self.runtimes, "rapido-propio"))], propio)

    def test_al_limpiar_un_modelo_se_van_sus_conversaciones(self):
        pesos = _escribir(os.path.join(self.nvme, "models", "viejo.gguf"), 5000)
        guardadas = _escribir(os.path.join(self.nvme, "splash", "cache", "viejo", "kv"), 1000)
        propuesta = {"tipo": "sin_uso", "ruta": pesos, "bytes": 5000, "modelo_id": "viejo", "nombre": "Viejo",
                     "motivo": "sin uso", "ejecutable_forzado": True}
        with mock.patch.object(self.limpieza, "raiz", lambda: self.nvme), \
                mock.patch.object(self.limpieza, "_papelera", lambda _c: None), \
                mock.patch.object(self.limpieza, "_quitar_override", lambda _i: None), \
                mock.patch("gestor_modelos.firmas.verificar", return_value=None), mock.patch.object(rutas, "exigir_nvme"):
            kw = {"propuesta": lambda: [], "sin_uso": lambda _d: [propuesta], "anteriores": lambda: [], "duplicados": lambda: [],
                  "textos": [], "descarga_viva": lambda: False, "protegidos": set()}
            datos = {"version_contrato": 1, "tipos": ["sin_uso"]}
            datos["seleccion"] = [self.limpieza.preparar(datos, **kw)["elementos"][0]["id"]]
            datos["confirmacion"] = {**self.limpieza.preparar(datos, **kw)["confirmacion"], "confirmado": True}
            self.assertEqual(len(self.limpieza.ejecutar(datos, **kw)["borrados"]), 1)
        self.assertFalse(os.path.exists(pesos))
        self.assertFalse(os.path.exists(guardadas))


class TestTerminal(Base):
    def correr(self, orden, *args, **kw) -> tuple[int, str]:
        salida = io.StringIO()
        with contextlib.redirect_stdout(salida), contextlib.redirect_stderr(salida):
            codigo = orden(*args, **kw)
        return codigo, salida.getvalue()

    def test_desinstalar_ensena_lo_que_pasara_y_donde_se_confirma(self):
        from gestor_modelos import espacio_terminal
        os.makedirs(os.path.join(self.runtimes, "rapido", "mi-compilacion"))
        codigo, texto = self.correr(espacio_terminal.desinstalar, "rapido")
        self.assertEqual(codigo, 0)
        self.assertIn("Doble seguirá con Lento", texto)
        self.assertIn("Solo no funcionará", texto)
        self.assertIn("mi-compilacion", texto, "dice lo que no se toca")
        self.assertIn("se confirman en Brida", texto)
        self.assertTrue(self.m.instalado("rapido"))
        self.assertEqual(self.correr(espacio_terminal.desinstalar, "ajeno")[0], 1)

    def test_liberar_lista_con_numeros_y_ensena_solo_los_elegidos(self):
        from gestor_modelos import espacio_terminal
        elementos = [{"id": c * 16, "bytes": GB, "nombre": n, "ubicacion": n, "motivo": "de prueba", "pierde": "Nada.", "ejecutable": e}
                     for c, n, e in (("a", "Uno", True), ("b", "Fijo", False), ("c", "Dos", True))]
        pedidas = []

        def preparar(datos):
            pedidas.append(datos.get("seleccion"))
            elegidos = [e for e in elementos if e["id"] in datos.get("seleccion", [])]
            return {"error": None, "elementos": elementos, "seleccion": {"elementos": elegidos, "destino": "Se borra."}}
        texto = self.correr(espacio_terminal.liberar, [], preparar=preparar)[1]
        self.assertIn("Dos", texto)
        self.assertNotIn("Fijo", texto, "lo que no se puede quitar no se ofrece")
        self.assertEqual(self.correr(espacio_terminal.liberar, ["9"], preparar=preparar)[0], 2)
        self.assertEqual(set(map(str, pedidas)), {"None"})
        texto = self.correr(espacio_terminal.liberar, ["2"], preparar=preparar)[1]
        self.assertEqual(pedidas[-1], ["c" * 16])
        self.assertIn("Dos", texto)
        self.assertNotIn("Uno", texto)
        self.assertIn("se confirman en Brida", texto)


if __name__ == "__main__":
    unittest.main()
