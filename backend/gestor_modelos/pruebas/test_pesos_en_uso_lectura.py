# portabilidad: fixture sintético — repositorios, carpetas y permisos inventados en una caché temporal
"""Leer quién usa cada modelo no se queda esperando a nadie ni repite trabajo: ni a un aviso de macOS, ni a un disco que no contesta,
ni una carpeta que ya se ha mirado."""
from __future__ import annotations

import os
import threading
import unicodedata
import unittest
from collections import Counter
from unittest import mock

from gestor_modelos import limpieza, limpieza_motores, permiso_macos, pesos_en_uso, rutas
from gestor_modelos.pruebas import test_pesos_en_uso_indirectos as comun

VIEJA, NUEVA = comun.VIEJA, comun.NUEVA


class Base(comun.Base):
    def setUp(self):
        super().setUp()
        self.casa = f"{self.v}/casa"
        os.makedirs(f"{self.casa}/Documents/proyecto")
        self.concedidos: set[str] = set()
        for objetivo, nombre, valor in ((permiso_macos, "_consultar", lambda servicio: servicio in self.concedidos),
                                        (permiso_macos, "_vistos", {}), (permiso_macos, "_VIGENCIA_S", -1),
                                        (permiso_macos.os.path, "expanduser", self._expandir)):
            parche = mock.patch.object(objetivo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def _expandir(self, ruta: str, _de_verdad=os.path.expanduser) -> str:
        return self.casa if ruta == "~" else _de_verdad(ruta)

    def _listadas(self) -> tuple[Counter, mock._patch]:
        veces, de_verdad = Counter(), os.scandir

        def scandir(ruta="."):
            veces[os.fspath(ruta)] += 1
            return de_verdad(ruta)
        return veces, mock.patch.object(pesos_en_uso.os, "scandir", scandir)


class TestPermiso(Base):
    def test_solo_se_pregunta_por_lo_que_macos_protege(self):
        fuera = self._enlace(f"{self.casa}/Documents/proyecto", f"{self.v}/atajo")
        for ruta, servicio in ((f"{self.casa}/Documents/proyecto", "DocumentsFolder"), (fuera, "DocumentsFolder"),
                               (f"{self.casa}/downloads/m.gguf", "DownloadsFolder"), (f"{self.casa}/Library/Containers", "AppData")):
            with self.subTest(ruta):
                self.concedidos = set()
                self.assertFalse(permiso_macos.deja_abrir(ruta))
                self.concedidos = {f"kTCCServiceSystemPolicy{servicio}"}
                self.assertTrue(permiso_macos.deja_abrir(ruta))
                self.concedidos = {"kTCCServiceSystemPolicyAllFiles"}
                self.assertTrue(permiso_macos.deja_abrir(ruta))
        self.concedidos = set()
        for ruta in (f"{self.casa}/Documentos", f"{self.casa}/Documents 2", f"{self.casa}/.config", "/usr/local/bin"):
            self.assertTrue(permiso_macos.deja_abrir(ruta), ruta)

    def test_una_carpeta_protegida_que_alguien_nombra_no_se_abre(self):
        self._escribir(f"{self.conf}/otro.sh", f"cd {self.casa}/Documents/proyecto && ./servidor modelos/m.gguf\n")
        for concedido in (False, True):
            self.concedidos = {"kTCCServiceSystemPolicyDocumentsFolder"} if concedido else set()
            veces, parche = self._listadas()
            with self.subTest(concedido=concedido), parche:
                pesos_en_uso.leer()
                self.assertEqual(any("/Documents" in r for r in veces), concedido, "abrirla enseñaría el aviso de macOS")

    def test_una_configuracion_protegida_que_no_se_lee_no_deja_ofrecer_nada(self):
        self._escribir(f"{self.casa}/Documents/proyecto/motor.yaml", "modelo: m.gguf\n")
        self._enlace(f"{self.casa}/Documents/proyecto/motor.yaml", f"{self.conf}/motor.yaml")
        with self.assertRaisesRegex(OSError, "motor.yaml"):
            pesos_en_uso.leer()

    def test_un_modelo_en_una_carpeta_protegida_no_pasa_por_uno_que_nadie_usa(self):
        """Lo que hay dentro no se puede mirar sin permiso: no se sabe qué enlaza, así que no se ofrece nada y se dice cuál es."""
        suelto = self.cache.guardar_comun(b"un peso suelto" * 90)
        modelo = f"{self.casa}/Documents/modelo"
        self._enlace(suelto, f"{modelo}/vision.gguf")
        self._escribir(f"{modelo}/m.gguf", "pesos")
        self._escribir(f"{self.casa}/Documents/ajustes/motor.yaml", f"modelo: {modelo}/vision.gguf\n")
        self.assertEqual(self._toca(suelto), [suelto], "nadie lo nombra todavía")

        def carpeta_enlazada():
            return self._enlace(f"{self.casa}/Documents/ajustes", f"{self.conf}/motor")

        def carpeta_del_modelo():
            self._escribir(f"{modelo}/config.json", "{}")
            return self._escribir(f"{self.conf}/motor.sh", f"motor --model {modelo}\n")
        for nombre, preparar in (("configuración en una carpeta enlazada", carpeta_enlazada), ("carpeta del modelo", carpeta_del_modelo),
                                 ("archivo del modelo", lambda: self._escribir(f"{self.conf}/motor.sh", f"motor -m {modelo}/m.gguf\n"))):
            with self.subTest(nombre):
                hecho = preparar()
                self.concedidos = set()
                with self.assertRaisesRegex(OSError, "motor|modelo"):
                    pesos_en_uso.leer()
                self.assertEqual(self._toca(suelto), [])
                self.concedidos = {"kTCCServiceSystemPolicyDocumentsFolder"}
                self.assertEqual(self._toca(suelto), [], "con permiso se ve que está en uso")
                os.unlink(hecho)


class TestSinEsperar(Base):
    def test_mientras_avanza_no_es_que_no_conteste(self):
        """Un disco lento con muchas carpetas tarda más que el plazo; colgado está el que no pasa de una."""
        de_verdad = os.scandir

        def lento(ruta="."):
            threading.Event().wait(0.12)
            return de_verdad(ruta)
        for n in range(8):
            self._escribir(f"{self.conf}/c{n}.sh", f"motor -m {self.v}/lentas/{n}/m.gguf\n")
            self._escribir(f"{self.v}/lentas/{n}/m.gguf", "pesos")
        with mock.patch.object(pesos_en_uso.os, "scandir", lento), mock.patch.object(pesos_en_uso, "_PLAZO_S", 0.5):
            pesos_en_uso.leer()

    def test_una_carpeta_que_no_contesta_se_nombra_y_no_se_ofrece_nada(self):
        suelto = self.cache.guardar_comun(b"un peso suelto" * 90)
        self.assertEqual(self._toca(suelto), [suelto])
        soltar, de_verdad = threading.Event(), os.scandir
        self.addCleanup(soltar.set)

        def scandir(ruta="."):
            if os.fspath(ruta) == self.agentes:
                soltar.wait(30)
            return de_verdad(ruta)
        with mock.patch.object(pesos_en_uso.os, "scandir", scandir), mock.patch.object(pesos_en_uso, "_PLAZO_S", 0.5):
            with self.assertRaisesRegex(OSError, "LaunchAgents"):
                pesos_en_uso.leer()
            self.assertEqual(self._toca(suelto), [])


class TestUnaSolaVez(Base):
    def test_cada_carpeta_se_lista_una_vez(self):
        montaje = f"{self.v}/montajes/m"
        nueva = self.cache.repo("org/m", {"m.gguf": comun.comun.TABLA}, commit=NUEVA)
        self._enlace(f"{nueva}/m.gguf", f"{montaje}/m.gguf")
        for i in range(12):
            self._escribir(f"{self.conf}/{i}.yaml", f"modelo: {montaje}/m.gguf\ncarpeta: {montaje}\n")
        veces, parche = self._listadas()
        with parche:
            usos = pesos_en_uso.leer()
        self.assertTrue(usos.quien(f"{nueva}/m.gguf"))
        self.assertEqual(veces[montaje], 1, veces.most_common(5))

    def test_una_ruta_que_acaba_en_punto_tambien_lleva_a_su_carpeta(self):
        suelto = self.cache.guardar_comun(b"un peso suelto" * 90)
        self._enlace(suelto, f"{self.v}/fuera/modelos/m.gguf")
        os.makedirs(f"{self.v}/fuera/modelos/sub")
        for final in ("", "/", "/.", "/sub/.."):
            with self.subTest(final):
                self._escribir(f"{self.conf}/motor.sh", f"motor --model {self.v}/fuera/modelos{final}\n")
                self.assertEqual(self._toca(suelto), [])

    def test_no_se_listan_los_discos_para_saber_si_un_nombre_esta(self):
        veces, parche = self._listadas()
        with parche:
            list(pesos_en_uso.Usos()._rutas_desde("/Volumes/no-esta-conectado/m.gguf"))
        self.assertNotIn("/Volumes", veces)

    def test_un_nombre_se_encuentra_este_como_este_escrito(self):
        """Antes de preguntar al disco se descarta lo que no puede estar: no puede descartar de más."""
        for nombre in ("Mi modelo (copia), v2.gguf", "Canción.gguf", "a", "MAYÚSCULAS.gguf", "x.y.z.gguf"):
            ruta = self._escribir(f"{self.v}/varios/{nombre}", b"pesos")
            for escrito in (nombre, unicodedata.normalize("NFD", nombre), nombre.upper(), nombre.lower()):
                with self.subTest(escrito):
                    halladas = set(pesos_en_uso.Usos()._rutas_en(f"abre {self.v}/varios/{escrito}, y sigue"))
                    self.assertTrue(any(os.path.samefile(h, ruta) for h in halladas), halladas)


class TestAlPreparar(Base):
    """La lista se enseña deprisa y, al confirmar, se mira otra vez."""

    def setUp(self):
        super().setUp()
        self.suelto = self.cache.guardar_comun(b"un peso suelto" * 90)
        propuesta = [{"tipo": "blob_sin_repo", "ruta": self.suelto, "bytes": 9}]
        self.kw = {"sin_uso": lambda d: [], "anteriores": lambda: [], "duplicados": lambda: [], "textos": [], "protegidos": set(),
                   "descarga_viva": lambda: False, "propuesta": lambda: propuesta, "propios": lambda *a: []}
        self.lecturas = mock.Mock(side_effect=pesos_en_uso.leer)
        parche = mock.patch.object(pesos_en_uso, "leer", self.lecturas)
        parche.start()
        self.addCleanup(parche.stop)
        if os.path.exists(archivo := rutas.estado("limpieza-usos.json")):
            os.unlink(archivo)

    def _preparar(self, **datos) -> dict:
        return limpieza.preparar({"version_contrato": 1, **datos}, **self.kw)

    def test_lo_de_los_motores_no_espera_a_los_modelos(self):
        with mock.patch.object(limpieza, "_textos_uso", side_effect=AssertionError("no hace falta")):
            sal = limpieza.preparar({"version_contrato": 1, "tipos": list(limpieza_motores.TIPOS)}, propios=lambda *a: [])
        self.assertEqual((sal["estado"], self.lecturas.call_count), ("ok", 0))

    def test_volver_a_abrir_la_lista_no_lo_lee_todo_otra_vez(self):
        primera, segunda = self._preparar(), self._preparar()
        self.assertEqual((primera["elementos"], self.lecturas.call_count), (segunda["elementos"], 1))
        self.assertTrue(primera["elementos"][0]["ejecutable"])
        self._catalogo(otro={"pesos": f"{self.v}/x.gguf"})
        self._preparar()
        self.assertEqual(self.lecturas.call_count, 2, "un modelo nuevo puede usar lo que sobraba")

    def test_al_elegirlo_se_mira_como_esta_ahora(self):
        elegido = self._preparar()["elementos"][0]["id"]
        self._enlace(self.suelto, f"{self.v}/fuera/m.gguf")
        self._escribir(f"{self.conf}/motor.yaml", f"modelo: {self.v}/fuera/m.gguf\n")
        sal = self._preparar(seleccion=[elegido])
        self.assertEqual((sal["estado"], sal["seleccion_invalida"]), ("error", [elegido]))

    def test_lo_que_no_se_pudo_mirar_no_se_recuerda(self):
        self.lecturas.side_effect = OSError("no responde")
        self.assertFalse(self._preparar()["elementos"][0]["ejecutable"])
        self.lecturas.side_effect, self.lecturas.return_value = None, mock.Mock(quien=lambda *a, **k: None)
        self.assertTrue(self._preparar()["elementos"][0]["ejecutable"])


if __name__ == "__main__":
    unittest.main()
