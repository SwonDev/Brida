"""Identidad y confianza de una raíz sin `volumen-nvme.json` (casos 1, 2 y 4).

La identidad se resuelve contra `almacenamiento.json` con la tabla de montajes del núcleo, la sonda tri-estado y
el veredicto de `verificar_volumen`. Ninguna prueba toca un volumen real: el montaje es una carpeta del sandbox
con su `statfs` simulado, y el recurso de red se sondea con un doble que no responde.
"""

from __future__ import annotations

import contextlib
import json
import os
import shutil
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import almacenamiento_config as ac
from gestor_modelos import motores, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores

RED = "red:smbfs://192.0.2.10/DatosPrueba"
CASA = tempfile.gettempdir()


def _statfs(tipo: str, punto: str, origen: str):
    datos = ac._StatFS()
    datos.f_fstypename = tipo.encode("ascii")
    datos.f_mntonname = os.fsencode(punto)
    datos.f_mntfromname = os.fsencode(origen)
    return datos


class _Base(unittest.TestCase):
    def setUp(self):
        ac._vaciar_cache()
        ac._CACHE_SONDEO.clear()
        ac._CACHE_MONTAJES[:] = [None, None]
        self.addCleanup(ac._vaciar_cache)
        self.addCleanup(ac._CACHE_SONDEO.clear)
        self.addCleanup(lambda: ac._CACHE_MONTAJES.__setitem__(slice(None), [None, None]))
        self.base = Path(tempfile.mkdtemp(prefix="r1-identidad-")).resolve()
        self.addCleanup(lambda: shutil.rmtree(self.base, ignore_errors=True))
        self.montaje = self.base / "DatosPrueba"
        self.raiz = self.montaje / "AI"
        self.raiz.mkdir(parents=True)
        self.tabla = [
            {"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
            {"punto": "/System/Volumes/Data", "tipo": "apfs", "origen": "/dev/disk3s5"},
            {"punto": str(self.montaje), "tipo": "smbfs", "origen": "//u@192.0.2.10/DatosPrueba"},
        ]
        for parche in (
            mock.patch.object(ac, "montajes", return_value=self.tabla),
            mock.patch.object(ac, "_GETFSSTAT", object()),
        ):
            parche.start()
            self.addCleanup(parche.stop)

    def configuracion(self, uuid: str = RED, ruta: Path | None = None, nombre: str = "DatosPrueba") -> dict:
        return {
            "version": 1,
            "protegerDiscoInterno": False,
            "adicionales": [],
            "troncal": {"nombre": nombre, "ruta": str(ruta or self.montaje), "uuid": uuid},
        }

    def _montaje_simulado(self, punto_statfs: str | None = None):
        from pathlib import Path as _P

        is_mount_real = _P.is_mount
        return (
            mock.patch.object(_P, "is_mount", new=lambda p: str(p) == str(self.montaje) or is_mount_real(p)),
            mock.patch.object(
                ac,
                "_leer_statfs",
                return_value=_statfs("smbfs", punto_statfs or str(self.montaje), "//u@192.0.2.10/DatosPrueba"),
            ),
            mock.patch.object(ac, "_uuid_del_volumen", return_value=RED),
            mock.patch.object(ac, "verificar_token_red", return_value=None),
            # La sonda TCP del montaje simulado se dobla: una prueba nunca abre 192.0.2.10 por la red real.
            mock.patch.object(ac, "_responde", return_value=True),
        )


class IdentidadDeRaizTests(_Base):
    def test_volumen_de_red_declarado_y_con_marca_es_verificada(self):
        parches = self._montaje_simulado()
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        identidad = ac.identidad_raiz(self.raiz, config=self.configuracion())
        self.assertEqual(identidad["confianza"], ac.VERIFICADA)
        self.assertEqual(identidad["punto"], str(self.montaje))
        self.assertEqual(identidad["volumen"], "DatosPrueba")
        self.assertEqual(identidad["tipo"], "red")
        self.assertTrue(identidad["declarado"])
        self.assertIsNone(identidad["motivo"])

    def test_caso_negativo_1_otro_volumen_en_el_mismo_punto_es_conflicto(self):
        """Otro disco montado en el mismo punto no se usa; la raíz es `conflicto` con su motivo."""
        parches = list(self._montaje_simulado())
        parches[2] = mock.patch.object(ac, "_uuid_del_volumen", return_value="AAAA-BBBB-CCCC-DDDD")
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        identidad = ac.identidad_raiz(self.raiz, config=self.configuracion())
        self.assertEqual(identidad["confianza"], ac.CONFLICTO)
        self.assertEqual(identidad["punto"], str(self.montaje))
        self.assertTrue(identidad["declarado"])
        self.assertIn("otro volumen", identidad["motivo"] or "")

    def test_marca_tofu_que_no_cuadra_es_conflicto(self):
        parches = list(self._montaje_simulado())
        parches[3] = mock.patch.object(ac, "verificar_token_red", return_value="su marca de identidad no coincide")
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        identidad = ac.identidad_raiz(self.raiz, config=self.configuracion())
        self.assertEqual(identidad["confianza"], ac.CONFLICTO)
        self.assertEqual(identidad["motivo"], "su marca de identidad no coincide")

    def test_volumen_desconectado(self):
        self.tabla[1:] = self.tabla[1:2]  # se retira el montaje del núcleo: el volumen ya no está montado
        identidad = ac.identidad_raiz(self.raiz, config=self.configuracion())
        self.assertEqual(identidad["confianza"], ac.DESCONECTADO)
        self.assertEqual(identidad["punto"], str(self.montaje))
        self.assertTrue(identidad["declarado"])
        self.assertEqual(identidad["tipo"], "red")
        self.assertIn("no está montado", identidad["motivo"])

    def test_disco_del_mac_es_local(self):
        identidad = ac.identidad_raiz(Path(CASA), config={"version": 1, "adicionales": []})
        self.assertEqual(identidad["confianza"], ac.LOCAL)
        self.assertEqual(identidad["tipo"], "local")
        self.assertIsNone(identidad["volumen"])
        self.assertIsNone(identidad["motivo"])

    def test_el_disco_del_mac_declarado_no_cubre_otros_puntos_de_montaje(self):
        from gestor_modelos import motores

        config = {"version": 1, "troncal": {"uuid": "x", "nombre": "Macintosh HD", "ruta": "/"},
                  "adicionales": [{"volumen": {"uuid": "y", "nombre": "Otro", "ruta": "/puntos/otro"}, "tipos": []}]}
        ausente = "/Volumes/DiscoViejo/AI/runtimes"
        with mock.patch.object(ac, "cargar", return_value=config):
            for ruta, confianza in ((ausente, ac.DESCONECTADO), ("/puntos/otro/AI", ac.DESCONECTADO),
                                    (str(Path.home()), ac.LOCAL)):
                with self.subTest(ruta):
                    self.assertEqual(ac.identidad_raiz(ruta)["confianza"], confianza)
            self.assertFalse(motores.destino_instalable(ausente))
            self.assertIsNone(ac.declaracion_de(ausente))
        montados = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                    {"punto": "/puntos/externo", "tipo": "apfs", "origen": "/dev/disk9s1"}]
        with mock.patch.object(ac, "montajes", return_value=montados):
            self.assertIsNone(ac.declaracion_de("/puntos/externo/AI", config=config))

    def test_volumen_externo_sin_declarar_es_conflicto(self):
        """Un volumen externo del que no se declaró identidad no se usa (la app lo declara primero)."""
        usb = self.base / "USB"
        (usb / "AI").mkdir(parents=True)
        tabla = self.tabla + [{"punto": str(usb), "tipo": "apfs", "origen": "/dev/disk9s1"}]
        with (
            mock.patch.object(ac, "montajes", return_value=tabla),
            mock.patch.object(Path, "is_mount", new=lambda p: str(p) in (str(self.montaje), str(usb))),
        ):
            identidad = ac.identidad_raiz(usb / "AI", config={"version": 1, "adicionales": []})
        self.assertEqual(identidad["confianza"], ac.CONFLICTO)
        self.assertEqual(identidad["tipo"], "externo")
        self.assertFalse(identidad["declarado"])
        self.assertIn("no está declarado", identidad["motivo"])

    def test_mismo_uuid_en_otro_punto_dice_donde_esta_declarado(self):
        """Un disco renombrado o desplazado a «Nombre 1» conserva su UUID. Se falla cerrado, pero el motivo dice
        dónde está declarado en vez de ocultarlo como «no está declarado»."""
        for nombre in ("DiscoRenombrado", "DatosPrueba 1"):
            with self.subTest(nombre=nombre):
                ac._vaciar_cache()
                punto = self.base / nombre
                (punto / "AI").mkdir(parents=True, exist_ok=True)
                tabla = [
                    {"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                    {"punto": str(punto), "tipo": "smbfs", "origen": "//u@192.0.2.10/DatosPrueba"},
                ]
                with (
                    mock.patch.object(ac, "montajes", return_value=tabla),
                    mock.patch.object(ac, "_GETFSSTAT", object()),
                    mock.patch.object(
                        ac, "_leer_statfs", return_value=_statfs("smbfs", str(punto), "//u@192.0.2.10/DatosPrueba")
                    ),
                    mock.patch.object(ac, "_uuid_del_volumen", return_value=RED),
                    mock.patch.object(ac, "verificar_token_red", return_value=None),
                    mock.patch.object(ac, "_responde", return_value=True),
                ):
                    identidad = ac.identidad_raiz(punto / "AI", config=self.configuracion())
                self.assertEqual(identidad["confianza"], ac.CONFLICTO)
                self.assertEqual(identidad["punto"], str(punto))
                self.assertFalse(identidad["declarado"])
                self.assertIn("está declarado en", identidad["motivo"] or "")
                self.assertIn(str(self.montaje), identidad["motivo"] or "")

    def test_caso_negativo_4_sonda_colgada_devuelve_colgado_sin_bloquear(self):
        """Una sonda que tarda 2 s devuelve `colgado` en menos de 1,05 s y no toca el montaje."""

        def sonda_que_no_responde(*_a, **_k):
            time.sleep(2.0)
            raise OSError("sin respuesta")

        tocadas = []
        lstat_real, stat_real, isdir_real = os.lstat, os.stat, os.path.isdir

        def espia(funcion, nombre):
            def llamada(ruta, *a, **k):
                if os.fspath(ruta).startswith(str(self.montaje)):
                    tocadas.append((nombre, os.fspath(ruta)))
                return funcion(ruta, *a, **k)

            return llamada

        inicio = time.monotonic()
        with (
            mock.patch.object(ac.socket, "create_connection", side_effect=sonda_que_no_responde),
            mock.patch("os.lstat", side_effect=espia(lstat_real, "lstat")),
            mock.patch("os.stat", side_effect=espia(stat_real, "stat")),
            mock.patch("os.path.isdir", side_effect=espia(isdir_real, "isdir")),
        ):
            identidad = ac.identidad_raiz(self.raiz, config=self.configuracion())
        transcurrido = time.monotonic() - inicio
        self.assertEqual(identidad["confianza"], ac.COLGADO)
        self.assertEqual(identidad["punto"], str(self.montaje))
        self.assertLess(transcurrido, 1.05, "la sonda colgada no puede superar el plazo de un segundo")
        self.assertEqual(tocadas, [], "no se puede tocar el montaje que no responde")

    def test_ruta_relativa_no_inventa_volumen(self):
        identidad = ac.identidad_raiz("AI", config=self.configuracion())
        self.assertEqual(identidad["confianza"], ac.DESCONECTADO)
        self.assertFalse(identidad["declarado"])
        self.assertEqual(identidad["motivo"], "su ruta no es una ruta absoluta")


class VolumenConfiableTests(_Base):
    def test_red_verificada_es_confiable_y_declara_montado(self):
        parches = self._montaje_simulado()
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        with (
            mock.patch.object(motores.rutas, "aislado", return_value=False),
            mock.patch.object(motores.rutas, "NVME", str(self.raiz)),
            mock.patch.object(ac, "cargar", return_value=self.configuracion()),
            parches_motores.parchear(motores, "_FICHA_MIGRADA", [True]),
        ):
            self.assertTrue(motores.volumen_confiable())
            self.assertTrue(motores.nvme_montado())

    def test_conflicto_no_es_confiable_ni_montado(self):
        parches = list(self._montaje_simulado())
        parches[2] = mock.patch.object(ac, "_uuid_del_volumen", return_value="AAAA-BBBB-CCCC-DDDD")
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        with (
            mock.patch.object(motores.rutas, "aislado", return_value=False),
            mock.patch.object(motores.rutas, "NVME", str(self.raiz)),
            mock.patch.object(ac, "cargar", return_value=self.configuracion()),
            parches_motores.parchear(motores, "_FICHA_MIGRADA", [True]),
        ):
            self.assertFalse(motores.volumen_confiable())
            self.assertFalse(motores.nvme_montado())

    def test_colgado_no_es_confiable(self):
        with (
            mock.patch.object(ac, "_responde", return_value=False),
            mock.patch.object(motores.rutas, "aislado", return_value=False),
            mock.patch.object(motores.rutas, "NVME", str(self.raiz)),
            mock.patch.object(ac, "cargar", return_value=self.configuracion()),
            parches_motores.parchear(motores, "_FICHA_MIGRADA", [True]),
        ):
            inicio = time.monotonic()
            self.assertFalse(motores.volumen_confiable())
            self.assertLess(time.monotonic() - inicio, 1.05, "el plazo total no puede superar un segundo")


class MigracionFichaTests(_Base):
    def _ficha(self, uuid: str) -> str:
        destino = self.base / "estado" / "volumen-nvme.json"
        destino.parent.mkdir(parents=True, exist_ok=True)
        destino.write_text(
            json.dumps({"uuid": uuid, "clave": [1, 2], "fijado": "2026-11-25 10:06:21"}), encoding="utf-8"
        )
        return str(destino)

    def _respaldos(self) -> list[str]:
        return sorted(p.name for p in (self.base / "estado").glob("volumen-nvme.json.bak-*"))

    def test_caso_negativo_2_la_ficha_caducada_se_aparta_y_la_red_queda_verificada(self):
        """UUID caducado + DatosPrueba declarado → `.bak-…`, `verificada`."""
        ficha = self._ficha("B274ABC8-0CD8-49C1-BA99-9BAF5213FED8")
        parches = self._montaje_simulado()
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        with self.assertLogs(ac.__name__, level="WARNING") as registro:
            resultado = ac.migrar_volumen_nvme(ficha, config=self.configuracion())
        self.assertEqual(resultado["estado"], "migrado")
        self.assertFalse(os.path.exists(ficha))
        self.assertTrue(os.path.exists(resultado["destino"]))
        self.assertEqual(len(self._respaldos()), 1)
        self.assertTrue(any("caducada" in linea for linea in registro.output))
        self.assertEqual(ac.identidad_raiz(self.raiz, config=self.configuracion())["confianza"], ac.VERIFICADA)

    def test_una_ficha_que_coincide_se_conserva(self):
        ficha = self._ficha(RED)
        resultado = ac.migrar_volumen_nvme(ficha, config=self.configuracion())
        self.assertEqual(resultado["estado"], "conservado")
        self.assertTrue(os.path.exists(ficha))
        self.assertEqual(self._respaldos(), [])

    def test_la_segunda_pasada_no_cambia_nada(self):
        ficha = self._ficha("B274ABC8-0CD8-49C1-BA99-9BAF5213FED8")
        primera = ac.migrar_volumen_nvme(ficha, config=self.configuracion())
        antes = sorted(os.listdir(self.base / "estado"))
        segunda = ac.migrar_volumen_nvme(ficha, config=self.configuracion())
        self.assertEqual(segunda["estado"], "ausente")
        self.assertEqual(sorted(os.listdir(self.base / "estado")), antes)
        self.assertEqual(len(self._respaldos()), 1)
        self.assertTrue(os.path.exists(primera["destino"]))

    def test_nunca_borra_y_una_ficha_ilegible_se_deja(self):
        destino = self.base / "estado" / "volumen-nvme.json"
        destino.parent.mkdir(parents=True, exist_ok=True)
        destino.write_text("{", encoding="utf-8")
        resultado = ac.migrar_volumen_nvme(str(destino), config=self.configuracion())
        self.assertEqual(resultado["estado"], "ilegible")
        self.assertTrue(destino.exists())
        self.assertEqual(self._respaldos(), [])

    def test_sin_ficha_no_hace_nada(self):
        resultado = ac.migrar_volumen_nvme(str(self.base / "no-existe.json"), config=self.configuracion())
        self.assertEqual(resultado["estado"], "ausente")

    def test_el_proceso_migra_una_sola_vez(self):
        ficha = self._ficha("B274ABC8-0CD8-49C1-BA99-9BAF5213FED8")
        with (
            parches_motores.parchear(motores, "_FICHA_MIGRADA", []),
            mock.patch.object(ac, "ARCHIVO_VOLUMEN_NVME", "volumen-nvme.json"),
            mock.patch.object(motores.rutas, "estado", return_value=ficha),
            mock.patch.object(ac, "cargar", return_value=self.configuracion()),
        ):
            primero = motores.migrar_ficha_volumen()
            segundo = motores.migrar_ficha_volumen()
        self.assertEqual(primero["estado"], "migrado")
        self.assertEqual(segundo["estado"], "ya_comprobada")
        self.assertEqual(len(self._respaldos()), 1)


class EnlacesSimbolicosTests(_Base):
    """La identidad se decide por el destino real, no por el texto del enlace."""

    def _red_simulada(self):
        for parche in self._montaje_simulado():
            parche.start()
            self.addCleanup(parche.stop)

    def test_enlace_local_a_red_declarada_es_verificada_no_local(self):
        self._red_simulada()
        enlace = self.base / "enlace_a_red"
        os.symlink(self.raiz, enlace)
        identidad = ac.identidad_raiz(enlace, config=self.configuracion())
        self.assertEqual(identidad["confianza"], ac.VERIFICADA)
        self.assertEqual(identidad["tipo"], "red")
        self.assertEqual(identidad["punto"], str(self.montaje))
        self.assertTrue(identidad["declarado"])

    def test_enlace_local_a_red_colgada_es_colgado(self):
        self._red_simulada()
        with mock.patch.object(ac, "_responde", return_value=False):
            ac._CACHE_SONDEO.clear()
            enlace = self.base / "enlace_a_red_caida"
            os.symlink(self.raiz, enlace)
            inicio = time.monotonic()
            identidad = ac.identidad_raiz(enlace, config=self.configuracion())
            transcurrido = time.monotonic() - inicio
        self.assertEqual(identidad["confianza"], ac.COLGADO)
        self.assertEqual(identidad["punto"], str(self.montaje))
        self.assertEqual(identidad["tipo"], "red")
        self.assertLess(transcurrido, 1.05, "la sonda colgada no puede superar el plazo de un segundo")

    def test_enlace_local_a_volumen_externo_no_declarado_es_conflicto(self):
        usb = self.base / "USB"
        (usb / "AI").mkdir(parents=True)
        self.tabla.append({"punto": str(usb), "tipo": "apfs", "origen": "/dev/disk9s1"})
        enlace = self.base / "enlace_a_usb"
        os.symlink(usb / "AI", enlace)
        identidad = ac.identidad_raiz(enlace, config={"version": 1, "adicionales": []})
        self.assertEqual(identidad["confianza"], ac.CONFLICTO)
        self.assertEqual(identidad["tipo"], "externo")
        self.assertEqual(identidad["punto"], str(usb))
        self.assertFalse(identidad["declarado"])
        self.assertIn("no está declarado", identidad["motivo"])

    def test_enlace_dentro_del_volumen_declarado_a_otro_volumen_es_conflicto(self):
        """Un enlace dentro del volumen declarado no puede heredar su confianza para irse a otro volumen."""
        usb = self.base / "USB"
        (usb / "AI").mkdir(parents=True)
        self.tabla.append({"punto": str(usb), "tipo": "apfs", "origen": "/dev/disk9s1"})
        salto = self.raiz / "salto"
        os.symlink(usb / "AI", salto)
        with mock.patch.object(ac, "_responde", return_value=True):
            identidad = ac.identidad_raiz(salto, config=self.configuracion())
        self.assertEqual(identidad["confianza"], ac.CONFLICTO)
        self.assertEqual(identidad["punto"], str(usb))
        self.assertEqual(identidad["tipo"], "externo")
        self.assertFalse(identidad["declarado"])

    def test_enlace_a_volumen_desmontado_no_se_disfraza_de_local(self):
        enlace = self.base / "enlace_a_desmontado"
        os.symlink("/Volumes/R1NoExiste/AI", enlace)
        identidad = ac.identidad_raiz(enlace, config={"version": 1, "adicionales": []})
        self.assertEqual(identidad["confianza"], ac.DESCONECTADO)
        self.assertEqual(identidad["punto"], "/Volumes/R1NoExiste")
        self.assertEqual(identidad["tipo"], "externo")
        self.assertIn("no está montado", identidad["motivo"])

    def test_un_bucle_de_enlaces_no_es_una_raiz_local(self):
        """Un bucle a→b→a agota los saltos: `conflicto` con motivo, nunca `local`."""
        a = self.base / "loop_a"
        b = self.base / "loop_b"
        os.symlink(b, a)
        os.symlink(a, b)
        identidad = ac.identidad_raiz(a, config={"version": 1, "adicionales": []})
        self.assertEqual(identidad["confianza"], ac.CONFLICTO)
        self.assertNotEqual(identidad["tipo"], "local")
        self.assertIn("bucle", identidad["motivo"] or "")

    def test_carpeta_nueva_dentro_del_volumen_red_sigue_verificada(self):
        """Una carpeta que aún no existe se clasifica por el prefijo real que sí existe."""
        self._red_simulada()
        nueva = self.raiz / "nueva" / "carpeta"
        identidad = ac.identidad_raiz(nueva, config=self.configuracion())
        self.assertEqual(identidad["confianza"], ac.VERIFICADA)
        self.assertEqual(identidad["tipo"], "red")
        self.assertEqual(identidad["punto"], str(self.montaje))


class _InstalacionDeMotor(_Base):
    """`motores.instalar` con `en_nvme` y `nvme_montado` reales, no doblados."""

    MOTOR = {
        "nombre": "Motor dedicado de prueba",
        "gestion": "registro",
        "clase": "runtime_dedicado",
        "binario": ".venv/bin/python",
        "origen": {"tipo": "pypi", "paquete": "prueba-dedicado"},
    }
    IDENT = "motor-dedicado-r1"

    def setUp(self):
        super().setUp()
        # Regla del producto: los runtimes viven en el Mac o en un disco conectado, nunca en red. La instalación
        # del caso 2 se hace en el Mac; los casos de red tienen sus propias pruebas de rechazo.
        self.dedicados = self.base / "mac" / "runtimes"
        self.dedicados.mkdir(parents=True, exist_ok=True)
        self.dedicados_red = self.raiz / "runtimes"
        self.dedicados_red.mkdir(parents=True, exist_ok=True)
        self.estado = self.base / "estado"
        self.estado.mkdir(parents=True, exist_ok=True)

    def _ficha(self, uuid: str) -> Path:
        ficha = self.estado / ac.ARCHIVO_VOLUMEN_NVME
        ficha.write_text(json.dumps({"uuid": uuid}), encoding="utf-8")
        return ficha

    def _instalar(self, *, dedicados: str | None = None) -> tuple[dict, list[str]]:
        llamadas: list[str] = []
        self.llamadas = llamadas
        with (
            parches_motores.parchear(motores, "registro", return_value={self.IDENT: self.MOTOR}),
            mock.patch.object(motores.rutas, "NVME", str(self.raiz)),
            mock.patch.object(motores.rutas, "RUNTIMES_DEDICADOS", str(dedicados or self.dedicados)),
            mock.patch.object(motores.rutas, "aislado", return_value=False),
            mock.patch.object(motores.rutas, "estado", side_effect=lambda nombre: str(self.estado / nombre)),
            mock.patch.object(ac, "cargar", return_value=self.configuracion()),
            parches_motores.parchear(motores, "_FICHA_MIGRADA", []),
            parches_motores.parchear(motores, "_versiones_propias", return_value=set()),
            parches_motores.parchear(motores, "fase_motor", lambda *a, **k: contextlib.nullcontext()),
            parches_motores.parchear(
                motores,
                "_instalar_en_etapa",
                lambda ident, m, info, *a, **k: (
                    llamadas.append(ident) or {"version": info["version"], "ruta": "instalador-falso"}
                ),
            ),
        ):
            resultado = motores.instalar(
                self.IDENT, lambda _b: ("ok", "doble"), {"version": "1.0.0", "asset": "x.whl", "sha256": "a" * 64}
            )
        return resultado, llamadas

    def test_un_runtime_en_red_verificada_se_rechaza_siempre(self):
        """Regla del producto: ni siquiera un volumen de red verificado sirve para un runtime."""
        for parche in self._montaje_simulado():
            parche.start()
            self.addCleanup(parche.stop)
        with (
            parches_motores.parchear(motores, "registro", return_value={self.IDENT: self.MOTOR}),
            mock.patch.object(motores.rutas, "aislado", return_value=False),
            mock.patch.object(motores.rutas, "NVME", str(self.raiz)),
            mock.patch.object(motores.rutas, "RUNTIMES_DEDICADOS", str(self.dedicados_red)),
        ):
            self.assertFalse(motores.destino_runtime_disponible(self.IDENT))
        with self.assertRaises(motores.SinMotor) as capturado:
            self._instalar(dedicados=str(self.dedicados_red))
        self.assertIn("nunca se instalan en red", str(capturado.exception))
        self.assertEqual(self.llamadas, [])

    def test_un_runtime_por_enlace_local_a_red_se_rechaza(self):
        """Un enlace local que apunta a red no disfraza el destino: la identidad lo resuelve y se rechaza."""
        enlace = self.base / "mac" / "enlace-a-red"
        os.symlink(self.raiz, enlace)
        for parche in self._montaje_simulado():
            parche.start()
            self.addCleanup(parche.stop)
        with (
            parches_motores.parchear(motores, "registro", return_value={self.IDENT: self.MOTOR}),
            mock.patch.object(motores.rutas, "aislado", return_value=False),
            mock.patch.object(motores.rutas, "NVME", str(self.raiz)),
            mock.patch.object(motores.rutas, "RUNTIMES_DEDICADOS", str(enlace)),
        ):
            self.assertFalse(motores.destino_runtime_disponible(self.IDENT))
        with self.assertRaises(motores.SinMotor) as capturado:
            self._instalar(dedicados=str(enlace))
        self.assertIn("nunca se instalan en red", str(capturado.exception))
        self.assertEqual(self.llamadas, [])

    def test_un_montaje_colgado_no_se_toca_al_decidir_el_destino(self):
        """La sonda tri-estado va delante: un montaje que no responde devuelve False sin lstat/stat/isdir."""
        parches = list(self._montaje_simulado())
        parches[-1] = mock.patch.object(ac, "_responde", return_value=False)
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        ac._CACHE_SONDEO.clear()
        ac._vaciar_cache()
        tocadas = []
        lstat_real, stat_real, isdir_real = os.lstat, os.stat, os.path.isdir

        def espia(funcion, nombre):
            def llamada(ruta, *a, **k):
                if os.fspath(ruta).startswith(str(self.montaje)):
                    tocadas.append((nombre, os.fspath(ruta)))
                return funcion(ruta, *a, **k)

            return llamada

        with (
            parches_motores.parchear(motores, "registro", return_value={self.IDENT: self.MOTOR}),
            mock.patch.object(motores.rutas, "aislado", return_value=False),
            mock.patch.object(motores.rutas, "NVME", str(self.raiz)),
            mock.patch.object(motores.rutas, "RUNTIMES_DEDICADOS", str(self.dedicados_red)),
            mock.patch("os.lstat", side_effect=espia(lstat_real, "lstat")),
            mock.patch("os.stat", side_effect=espia(stat_real, "stat")),
            mock.patch("os.path.isdir", side_effect=espia(isdir_real, "isdir")),
        ):
            inicio = time.monotonic()
            disponible = motores.destino_runtime_disponible(self.IDENT)
            transcurrido = time.monotonic() - inicio
        self.assertFalse(disponible)
        self.assertLess(transcurrido, 1.05, "la decisión no puede superar el plazo de un segundo")
        self.assertEqual(tocadas, [], "no se puede tocar el montaje colgado")

    def test_caso_1_conflicto_no_llega_al_instalador(self):
        parches = list(self._montaje_simulado())
        parches[2] = mock.patch.object(ac, "_uuid_del_volumen", return_value="AAAA-BBBB-CCCC-DDDD")
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        with self.assertRaises(motores.SinMotor) as capturado:
            self._instalar(dedicados=str(self.dedicados_red))
        self.assertIn("nunca se instalan en red", str(capturado.exception))
        self.assertEqual(self.llamadas, [], "no se puede tocar el instalador")

    def test_caso_2_ficha_caducada_migrada_y_llega_al_instalador(self):
        ficha = self._ficha("B274ABC8-0CD8-49C1-BA99-9BAF5213FED8")
        for parche in self._montaje_simulado():
            parche.start()
            self.addCleanup(parche.stop)
        # La ficha caducada se migra en el arranque de la identidad; el runtime local no necesita el volumen.
        with (
            mock.patch.object(motores.rutas, "estado", side_effect=lambda nombre: str(self.estado / nombre)),
            parches_motores.parchear(motores, "_FICHA_MIGRADA", []),
        ):
            self.assertEqual(motores.migrar_ficha_volumen()["estado"], "migrado")
        resultado, llamadas = self._instalar()
        self.assertEqual(llamadas, [self.IDENT])
        self.assertEqual(resultado["ruta"], "instalador-falso")
        self.assertFalse(ficha.exists(), "la ficha caducada se migró antes de instalar")
        self.assertEqual(len(list(self.estado.glob(ac.ARCHIVO_VOLUMEN_NVME + ".bak-*"))), 1)


class IdentidadDeLaRaizMontadaTests(_Base):
    """"""

    def test_m1_un_archivo_regular_no_es_un_volumen_montado(self):
        archivo = self.base / "no-es-un-volumen"
        archivo.write_text("x", encoding="utf-8")
        with mock.patch.object(motores.rutas, "NVME", str(archivo)):
            self.assertFalse(motores.nvme_montado())

    def test_m2_aislado_no_consulta_la_identidad_en_ninguna_de_las_dos(self):
        """`volumen_confiable` y `nvme_montado` tratan igual el estado aislado: sin identidad de volumen."""
        with (
            mock.patch.object(motores.rutas, "aislado", return_value=True),
            mock.patch.object(motores.rutas, "NVME", str(self.raiz)),
            parches_motores.parchear(motores, "identidad_nvme", side_effect=AssertionError("no debe consultarse")),
            mock.patch.object(ac, "_responde", return_value=True),
        ):
            self.assertTrue(motores.volumen_confiable())
            self.assertTrue(motores.nvme_montado())

    def test_m2_aislado_sigue_exigiendo_que_la_carpeta_exista(self):
        with (
            mock.patch.object(motores.rutas, "aislado", return_value=True),
            mock.patch.object(motores.rutas, "NVME", str(self.base / "no-existe")),
        ):
            self.assertTrue(motores.volumen_confiable())
            self.assertFalse(motores.nvme_montado())

    def test_estado_troncal_usa_el_config_inyectado(self):
        """`estado_troncal(config)` no puede leer `protegerDiscoInterno` del disco: decide con el config que recibe."""
        protegida = {
            "version": 1,
            "protegerDiscoInterno": True,
            "adicionales": [],
            "troncal": {"nombre": "Mac", "ruta": "/", "uuid": "cualquier-identificador"},
        }
        sin_proteger = {**protegida, "protegerDiscoInterno": False}
        with (
            mock.patch.object(ac, "cargar", return_value=sin_proteger),
            mock.patch.object(ac, "_es_el_volumen_esperado", return_value=True),
        ):
            estado = ac.estado_troncal(protegida)
        self.assertEqual(estado["estado"], ac.SIN_VERIFICAR)
        self.assertEqual(estado["motivo"], "el disco del Mac está protegido")

    def test_m3_verificar_volumen_usa_el_proteger_del_config_inyectado(self):
        """Sin el config inyectado leería el `almacenamiento.json` de disco y no vería la protección."""
        protegida = dict(self.configuracion(), protegerDiscoInterno=True)
        with (
            mock.patch.object(
                ac, "cargar", return_value={"version": 1, "adicionales": [], "protegerDiscoInterno": False}
            ),
            mock.patch.object(ac, "_es_el_volumen_esperado", return_value=True),
        ):
            veredicto = ac.verificar_volumen({"ruta": "/", "uuid": "cualquier-identificador"}, config=protegida)
        self.assertEqual(veredicto["estado"], ac.SIN_VERIFICAR)
        self.assertEqual(veredicto["motivo"], "el disco del Mac está protegido")

    def test_m1_la_cache_corta_evita_leer_la_marca_en_cada_llamada(self):
        """En caliente (34 motores) no se relee el token TOFU del volumen de red en cada identidad."""
        for parche in self._montaje_simulado():
            parche.start()
            self.addCleanup(parche.stop)
        leidas: list[tuple] = []
        with mock.patch.object(ac, "verificar_token_red", side_effect=lambda *a: leidas.append(a) or None):
            for _ in range(34):
                self.assertEqual(ac.identidad_raiz(self.raiz, config=self.configuracion())["confianza"], ac.VERIFICADA)
        self.assertEqual(len(leidas), 1, "la caché corta debe evitar 34 lecturas de la marca de red")

    def test_m1_un_cambio_de_configuracion_no_reutiliza_la_cache(self):
        for parche in self._montaje_simulado():
            parche.start()
            self.addCleanup(parche.stop)
        self.assertEqual(ac.identidad_raiz(self.raiz, config=self.configuracion())["confianza"], ac.VERIFICADA)
        otra = dict(
            self.configuracion(),
            troncal={"nombre": "Otra", "ruta": str(self.montaje), "uuid": "AAAA-BBBB-CCCC-DDDD"},
        )
        self.assertEqual(ac.identidad_raiz(self.raiz, config=otra)["confianza"], ac.CONFLICTO)

    def test_m3_identidad_raiz_pasa_su_config_a_verificar_volumen(self):
        for parche in self._montaje_simulado():
            parche.start()
            self.addCleanup(parche.stop)
        protegida = dict(self.configuracion(), protegerDiscoInterno=True)
        visto: dict = {}

        def falso(asignacion, *, config=None):
            visto["config"] = config
            return {"estado": ac.CONECTADO, "raiz": Path(self.raiz), "punto": Path(self.montaje), "motivo": None}

        with mock.patch.object(ac, "verificar_volumen", side_effect=falso):
            identidad = ac.identidad_raiz(self.raiz, config=protegida)
        self.assertIs(visto["config"], protegida)
        self.assertEqual(identidad["confianza"], ac.VERIFICADA)


if __name__ == "__main__":
    unittest.main()
