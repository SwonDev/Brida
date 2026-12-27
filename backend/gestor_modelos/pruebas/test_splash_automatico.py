"""Splash siempre al día: nada automático lo retiene. Sin red ni estado real: GitHub, las descargas y los modelos se simulan;
las carpetas, los enlaces y lo que se guarda son de verdad.
"""

from __future__ import annotations

import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import (  # noqa: E402
    decisiones_motores, humo_fixtures, mantenedores, motores, motores_desinstalados, motores_prueba, motores_situacion,
    paridad_motores, procedencia, prueba_vision, rutas, util,
)
from gestor_modelos import splash_automatico as sa  # noqa: E402
from gestor_modelos.pruebas import _origen  # noqa: E402


PROBAR = sa.probar


def fixture_humo_735():
    return humo_fixtures.cargar(sa.SMOKE_FIXTURE_ID, raiz=sa.SMOKE_FIXTURES)


def cargar(orden: str):
    cargador = importlib.machinery.SourceFileLoader(orden.replace("-", "_") + "_splash", os.path.join(LIB, "bin", orden))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


def publicada(version: str, **campos) -> dict:
    nombre = f"splash-{version}-arm64-macos26.tar.gz"
    return {"tag_name": version, "body": "", "published_at": "2026-12-25T14:56:28Z", "draft": False, "prerelease": False,
            "assets": [{"name": nombre, "digest": "sha256:" + "a" * 64, "size": 1,
                        "browser_download_url": f"https://ejemplo.invalid/{nombre}"}], **campos}


class TestFixtureHumo(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="splash-humo-", dir=rutas.NVME_PRUEBAS)
        raiz_fixtures = Path(self.tmp) / "fixtures"
        raiz_fixtures.mkdir()
        shutil.copytree(
            Path(sa.SMOKE_FIXTURES) / sa.SMOKE_FIXTURE_ID,
            raiz_fixtures / sa.SMOKE_FIXTURE_ID,
        )
        self.raiz = Path(self.tmp) / "runtime"
        ejecutable = self.raiz / "1.8.2" / "splash" / "engine" / "splash"
        ejecutable.parent.mkdir(parents=True)
        ejecutable.write_text("stub", encoding="utf-8")
        ejecutable.chmod(0o700)
        self.parches = [
            mock.patch.object(sa, "SMOKE_FIXTURES", str(raiz_fixtures)),
            mock.patch.object(sa, "RAIZ", str(self.raiz)),
            mock.patch.object(sa, "H", self.tmp),
            mock.patch.object(sa, "DIR", self.tmp),
        ]
        for parche in self.parches:
            parche.start()
        self.addCleanup(self.desparchar)
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def desparchar(self):
        for parche in reversed(self.parches):
            parche.stop()

    def test_comprobar_humo_valida_manifest_y_sha_antes_de_invocar(self):
        fixture = fixture_humo_735()
        manifiesto = json.loads(
            (Path(sa.SMOKE_FIXTURES) / sa.SMOKE_FIXTURE_ID / "manifest.json").read_text(
                encoding="utf-8"
            )
        )
        self.assertEqual(
            manifiesto["revision"], "0bdc580634ceac4c4d921f452777bf44228de9af"
        )
        origen = (Path(sa.SMOKE_FIXTURES) / sa.SMOKE_FIXTURE_ID / "ORIGEN.txt").read_text(
            encoding="utf-8"
        )
        self.assertIn("5703cc202c340ac1bfcaa761345d5fd4cfc1d21c", origen)
        with mock.patch.object(
            sa.subprocess,
            "run",
            return_value=mock.Mock(returncode=0, stdout="ok", stderr=""),
        ) as ejecutar:
            correcto, motivo = sa.comprobar_humo("1.8.2")

        self.assertTrue(correcto, motivo)
        comando = ejecutar.call_args.args[0]
        self.assertEqual(comando[-2], fixture.ruta_archivo("config"))
        self.assertEqual(comando[-1], fixture.ruta_modelo())

    def test_comprobar_humo_rechaza_sha_incorrecto_sin_invocar(self):
        gguf = next((Path(self.tmp) / "fixtures" / "splash-735" / "headers").glob("*.gguf"))
        alterado = bytearray(gguf.read_bytes())
        alterado[0] ^= 1
        gguf.write_bytes(alterado)
        with mock.patch.object(sa.subprocess, "run") as ejecutar:
            correcto, motivo = sa.comprobar_humo("1.8.2")

        self.assertFalse(correcto)
        self.assertIn("SHA-256 no coincide", motivo)
        ejecutar.assert_not_called()

    def test_empaquetado_incluye_solo_splash_735_y_el_humo_leido_desde_la_copia(self):
        raiz_borrador = Path(__file__).resolve().parents[3]
        empaquetador = (raiz_borrador / "App" / "empaquetar.sh").read_text(
            encoding="utf-8"
        )
        inicio = empaquetador.index("    rsync -a \\", empaquetador.index("# Backend Python canónico dentro del bundle"))
        fin = empaquetador.index('        "$BACKEND_ORIGEN/"', inicio)
        filtros = re.findall(r"--(include|exclude)\s+(['\"])(.*?)\2", empaquetador[inicio:fin])
        opciones = []
        for tipo, _comilla, valor in filtros:
            opciones.extend((f"--{tipo}", valor))

        self.assertIn(
            "backend/gestor_modelos/fixtures_prueba/splash-735/manifest.json",
            empaquetador.split("for pieza_backend in", 1)[1].split("; do", 1)[0],
        )
        patrones = [valor for _tipo, _comilla, valor in filtros]
        self.assertIn("gestor_modelos/fixtures_prueba/splash-735/***", patrones)
        self.assertIn("fixtures_prueba", patrones)
        self.assertLess(
            patrones.index("gestor_modelos/fixtures_prueba/splash-735/***"),
            patrones.index("fixtures_prueba"),
        )

        backend = Path(__file__).resolve().parents[2]
        copia = Path(self.tmp) / "backend-empaquetado"
        copia.mkdir()
        subprocess.run(
            ["/usr/bin/rsync", "-a", *opciones, f"{backend}/", f"{copia}/"],
            check=True,
            capture_output=True,
            text=True,
        )
        fixture_copiada = copia / "gestor_modelos" / "fixtures_prueba"
        self.assertEqual(sorted(ruta.name for ruta in fixture_copiada.iterdir()), ["splash-735"])

        comandos = []

        def ejecutar_humo(comando, **_kwargs):
            comandos.append(comando)
            ruta_manifest = fixture_copiada / "splash-735" / "manifest.json"
            contenido = json.loads(ruta_manifest.read_text(encoding="utf-8"))
            for archivo in contenido["archivos"]:
                ruta = fixture_copiada / "splash-735" / archivo["ruta"]
                bytes_archivo = ruta.read_bytes()
                self.assertEqual(len(bytes_archivo), archivo["bytes"])
                self.assertEqual(
                    hashlib.sha256(bytes_archivo).hexdigest(), archivo["sha256"]
                )
            self.assertEqual(
                Path(comando[-2]),
                copia
                / "gestor_modelos"
                / "fixtures_prueba"
                / "splash-735"
                / "config.json",
            )
            self.assertEqual(
                Path(comando[-1]),
                copia
                / "gestor_modelos"
                / "fixtures_prueba"
                / "splash-735"
                / "headers"
            )
            return mock.Mock(returncode=0, stdout="ok", stderr="")

        with (
            mock.patch.object(sa, "SMOKE_FIXTURES", str(fixture_copiada)),
            mock.patch.object(sa.subprocess, "run", side_effect=ejecutar_humo),
        ):
            correcto, motivo = sa.comprobar_humo("1.8.2")

        self.assertTrue(correcto, motivo)
        self.assertEqual(len(comandos), 1)
        self.assertIn(str(copia), comandos[0][-2])


class Base(unittest.TestCase):
    """Una carpeta de motores vacía, como en un Mac nuevo, y el estado de Brida limpio."""

    def setUp(self):
        self.assertTrue(rutas.PRUEBA)
        self.raiz = Path(sa.RAIZ)
        self.estado = [Path(p) for p in (motores_prueba.ESTADO, sa.GITHUB_CACHE, sa.INTENTO, sa.SIN_CONTESTAR, sa.AUDIT, motores.MALOS,
                                         decisiones_motores.ARCHIVO, motores_desinstalados.ARCHIVO)]
        self.limpiar()
        self.addCleanup(self.limpiar)
        self.consultadas = []
        self.descargadas = []
        self.probar = self.parchear(sa, "probar", mock.Mock(return_value=("ok", "contesta")))
        self.parchear(motores, "_descargar", self._descargar)

    def limpiar(self):
        shutil.rmtree(self.raiz, ignore_errors=True)
        for ruta in self.estado:
            ruta.unlink(missing_ok=True)

    def parchear(self, objeto, nombre, valor):
        parche = mock.patch.object(objeto, nombre, valor)
        self.addCleanup(parche.stop)
        parche.start()
        return valor

    def _descargar(self, url, destino, _sha, _tam):
        self.descargadas.append(url)
        with tarfile.open(destino, "w:gz") as t:
            for ruta in ("install/launcher.py", "python/bin/python3", "engine/splash"):
                dato = tarfile.TarInfo(f"splash-paquete/{ruta}")
                dato.size, dato.mode = 2, 0o755
                t.addfile(dato, io.BytesIO(b"#!"))
        return "a" * 64

    def en_disco(self, *versiones, actual=None):
        for version in versiones:
            python = Path(sa.python_de(version))
            python.parent.mkdir(parents=True)
            python.write_text("#!/bin/sh\n", encoding="utf-8")
            python.chmod(0o755)
            _origen.escribir(self.raiz / version, "splash")
        if actual:
            os.symlink(actual, self.raiz / "actual")

    def pasada(self, *publicadas, **opciones):
        def consultar(ruta):
            self.consultadas.append(ruta)
            return [publicada(p) if isinstance(p, str) else p for p in publicadas]

        return sa.ciclo(forzar=True, consultar=consultar, **opciones)

    def fallo(self):
        return motores_prueba._fallo("splash").get("version")


class TestSiempreLaUltima(Base):
    def test_un_mac_nuevo_la_descarga_y_la_usa(self):
        self.assertEqual(self.pasada("1.9.2", "1.9.1"), "al día: 1.9.2")
        self.assertEqual((sa.enlace("actual"), sa.enlace("anterior")), ("1.9.2", None))
        self.assertEqual(motores.binario("splash"), str(self.raiz / "actual/splash/python/bin/python3"))
        self.assertEqual(motores.frenos("splash"), [])
        self.assertFalse(procedencia.es_suya(sa.RAIZ))   # la reconoce como puesta por Brida
        self.probar.assert_not_called()   # no hay otra a la que volver: se usa

    def test_no_se_lee_ninguna_incidencia(self):
        """El Brida dejó de entender el comentario con el que se cerró la #735 y Splash no se podía instalar."""
        self.pasada("1.9.2")
        self.assertEqual(self.consultadas, [f"repos/{sa.REPO}/releases?per_page=10"])

    def test_desde_cualquier_version_anterior_pasa_a_la_ultima(self):
        for vieja in ("1.7.7", "1.8.0", "1.9.1"):
            with self.subTest(vieja):
                self.limpiar()
                self.en_disco(vieja, actual=vieja)
                self.assertEqual(self.pasada("1.9.2"), f"actualizado de {vieja} a 1.9.2")
                self.assertEqual((sa.enlace("actual"), sa.enlace("anterior")), ("1.9.2", vieja))

    def test_ni_una_previa_ni_un_borrador_cuentan(self):
        self.pasada(publicada("2.0.0", prerelease=True), publicada("1.9.9", draft=True), "1.9.2")
        self.assertEqual(sa.enlace("actual"), "1.9.2")

    def test_no_poder_probarla_no_la_retiene(self):
        self.en_disco("1.9.1", actual="1.9.1")
        self.probar.return_value = ("aplazada", "hay modelos respondiendo")
        self.assertEqual(self.pasada("1.9.2"), "actualizado de 1.9.1 a 1.9.2")

    def test_si_la_descarga_falla_sigue_la_que_hay(self):
        self.en_disco("1.9.1", actual="1.9.1")
        self.parchear(motores, "_descargar", mock.Mock(side_effect=OSError("sin conexión")))
        self.assertEqual(self.pasada("1.9.2"), "no pude instalar 1.9.2")
        self.assertEqual(sa.enlace("actual"), "1.9.1")
        self.assertEqual(os.listdir(self.raiz).count("1.9.2"), 0)

    def test_la_que_puso_la_persona_no_se_toca_hasta_que_lo_pide(self):
        self.en_disco("1.9.1", actual="1.9.1")
        (self.raiz / "1.9.1/ORIGEN.txt").write_text("compilada por mí", encoding="utf-8")
        self.pasada("1.9.2")
        self.assertEqual(sa.enlace("actual"), "1.9.1")
        self.assertEqual(self.descargadas, [])
        self.pasada("1.9.2", pedido=True)
        self.assertEqual(sa.enlace("actual"), "1.9.2")


class TestVueltaAtras(Base):
    def setUp(self):
        super().setUp()
        self.en_disco("1.9.1", actual="1.9.1")

    def test_si_no_contesta_sigue_la_anterior_lo_dice_y_se_reintenta(self):
        self.probar.return_value = ("fallo", "no contesta con Demo")
        resultado = self.pasada("1.9.2")
        self.assertEqual((sa.enlace("actual"), self.fallo()), ("1.9.1", "1.9.2"))
        situacion, porque = motores_situacion.de("1.9.1", None, True, resultado)
        self.assertEqual(situacion, motores_situacion.ACTUALIZACION)
        self.assertTrue({"1.9.2", "1.9.1"} <= set(re.findall(r"1\.9\.\d", porque)), porque)
        # Reintentar no es dejar a la persona sin modelo: con un fallo conocido se prueba antes de ponerla.
        self.probar.return_value = ("aplazada", "hay modelos respondiendo")
        self.pasada("1.9.2")
        self.assertEqual(sa.enlace("actual"), "1.9.1")
        self.probar.return_value = ("ok", "contesta")
        self.assertEqual(self.pasada("1.9.2"), "actualizado de 1.9.1 a 1.9.2")
        self.assertIsNone(self.fallo())

    def test_no_poder_probar_la_que_fallo_es_esperar_no_otro_fallo(self):
        """El se anotó «vuelta de 1.9.2 a 1.9.1: hay modelos respondiendo» y nadie volvió a intentarlo en horas."""
        self.probar.return_value = ("fallo", "no contesta con Demo")
        self.pasada("1.9.2")
        fallo = motores_prueba._fallo("splash")
        self.probar.return_value = ("aplazada", "hay modelos respondiendo: Demo")
        resultado = self.pasada("1.9.2")
        self.assertEqual(resultado, "1.9.2 lista, pendiente de prueba (hay modelos respondiendo: Demo)")
        self.assertTrue(sa.pendiente(resultado))
        self.assertEqual(motores_prueba._fallo("splash"), fallo, "esperar no gasta intentos ni cambia el motivo")
        self.assertIn("hay modelos respondiendo", motores_situacion.de("1.9.1", None, True, resultado)[1])
        motores_prueba.anotar_estado("splash", instalada="1.9.1", resultado=resultado)
        lanzadas = []
        for libre, minuto, espera in ((False, 0, 0), (True, 1, 0), (True, 20, 1)):
            with mock.patch.object(motores_prueba, "nadie_trabajando", lambda libre=libre: (libre, "")):
                sa.quizas_actualizar(ahora=time.time() + minuto * 60, lanzar=lambda *a, **k: lanzadas.append(a))
            self.assertEqual(len(lanzadas), espera, (libre, minuto))

    def test_si_la_pide_la_persona_se_pone_aunque_no_se_pueda_probar(self):
        self.probar.return_value = ("fallo", "no contesta con Demo")
        self.pasada("1.9.2")
        self.probar.return_value = ("aplazada", "hay modelos respondiendo")
        self.assertEqual(self.pasada("1.9.2", pedido=True), "actualizado de 1.9.1 a 1.9.2")

    def test_su_orden_sale_con_el_codigo_de_lo_aplazado(self):
        orden = cargar("splash-actualizar")
        for resultado, codigo in (("1.9.2 lista, pendiente de prueba (hay modelos respondiendo)", 75), ("al día: 1.9.2", 0)):
            with mock.patch.object(sa, "ciclo", return_value=resultado), mock.patch.object(sa, "recargar", return_value=[]), \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(orden.main([]), codigo)

    def test_el_fallo_de_una_version_no_alcanza_a_la_siguiente(self):
        self.probar.return_value = ("fallo", "no contesta con Demo")
        self.pasada("1.9.2")
        self.probar.return_value = ("aplazada", "hay modelos respondiendo")
        self.pasada("1.9.3")
        self.assertEqual(sa.enlace("actual"), "1.9.3")

    def test_el_gestor_vuelve_a_la_anterior_si_no_arranca_al_encender_un_modelo(self):
        self.pasada("1.9.2")
        servidor = cargar("mcode-servidor")
        fabrica = next(c for c in vars(servidor).values() if isinstance(c, type) and hasattr(c, "vetar_version"))
        fabrica.vetar_version(object.__new__(fabrica), str(self.raiz / "actual/splash/python/bin/python3"))
        self.assertEqual((sa.enlace("actual"), self.fallo()), ("1.9.1", "1.9.2"))
        ficha = util.leer_json(motores_prueba.ESTADO, {})["splash"]
        self.assertTrue(ficha["resultado"].startswith("vuelta de 1.9.2 a 1.9.1: "))
        vetados = Path(rutas.H, ".minimax/runtimes-vetados.json")
        self.assertNotIn("splash", util.leer_json(str(vetados), {}) or {})
        self.pasada("1.9.2")
        self.assertEqual(sa.enlace("actual"), "1.9.2")   # se reintenta

    def test_no_poder_comprobarla_no_es_que_falle(self):
        self.probar = self.parchear(sa, "probar", PROBAR)
        self.parchear(paridad_motores, "responde", mock.Mock(side_effect=AssertionError("no se llega a encender")))
        with mock.patch.object(sa, "comprobar_humo", return_value=(None, "falta el archivo de prueba")):
            self.assertEqual(self.pasada("1.9.2"), "actualizado de 1.9.1 a 1.9.2")

    # ── un modelo con servicio propio ejecuta el motor directamente: nadie más ve que no arranca ──
    def test_un_servicio_que_no_arranca_vuelve_a_la_anterior(self):
        self.pasada("1.9.2")
        con = []
        self.assertTrue(sa.recuperar("splash", lambda: con.append(sa.enlace("actual")) or True))
        self.assertEqual((con, sa.enlace("actual"), self.fallo()), (["1.9.1"], "1.9.1", "1.9.2"))

    def test_si_tampoco_arranca_con_la_anterior_no_es_culpa_de_la_version(self):
        self.pasada("1.9.2")
        self.assertFalse(sa.recuperar("splash", lambda: False))
        self.assertEqual((sa.enlace("actual"), self.fallo()), ("1.9.2", None))
        self.assertFalse(sa.recuperar("omlx", mock.Mock(side_effect=AssertionError("otro motor"))))

    def servicio(self, *, ocupado=False, funciona=lambda: True, espera=None):
        """Un modelo cargado con la 1.9.1 cuando la activa ya es la 1.9.2. Devuelve con qué versión se reinició cada vez."""
        from gestor_modelos import carga, convivencia, estado, procesos, servicio_launchd
        self.pasada("1.9.2")
        reinicios = []
        spec = {"motor": "splash", "propio": True, "servicio": "x.modelo.demo", "puerto": 8812}
        with (mock.patch.object(estado, "catalogo", return_value={"demo": spec}),
              mock.patch.object(carga, "_activo", return_value={"salud": True, "puerto": 8812}),
              mock.patch.object(carga, "contestando", return_value=ocupado),
              mock.patch.object(procesos, "con_clientes", return_value=False),
              mock.patch.object(procesos, "oyentes", return_value=[1]),
              mock.patch.object(procesos, "orden_de", return_value=f"{os.path.realpath(sa.RAIZ)}/1.9.1/splash/python -m x"),
              mock.patch.object(convivencia, "espera_desde", return_value=espera),
              mock.patch.object(sa, "_funciona", lambda *_: funciona()),
              mock.patch.object(servicio_launchd, "encender", lambda _s, reiniciar, plazo: (
                  reinicios.append(sa.enlace("actual")) or 0, ""))):
            sa.recargar()
        return reinicios

    def test_un_modelo_que_nadie_usa_pasa_a_la_activa(self):
        self.assertEqual(self.servicio(), ["1.9.2"])
        self.assertEqual(sa.enlace("actual"), "1.9.2")

    def test_no_se_corta_una_respuesta(self):
        self.assertEqual(self.servicio(ocupado=True), [])

    def test_si_al_recargarlo_no_contesta_se_vuelve_a_la_que_funcionaba(self):
        self.assertEqual(self.servicio(funciona=lambda: sa.enlace("actual") == "1.9.1"), ["1.9.2", "1.9.1"])
        self.assertEqual((sa.enlace("actual"), self.fallo()), ("1.9.1", "1.9.2"))

    def test_si_no_contesta_con_ninguna_no_se_reinicia_en_cada_pasada(self):
        self.assertEqual(self.servicio(funciona=lambda: False), ["1.9.2", "1.9.1"])
        self.assertEqual(self.servicio(funciona=lambda: False), [])
        sa.guardar(sa.SIN_CONTESTAR, {"demo": {"version": "1.9.1", "en": time.time()}})   # falló con otra
        self.assertEqual(self.servicio(), ["1.9.2"])

    def test_un_modelo_que_empieza_pensando_contesta(self):
        """Con cuatro fichas uno que razona solo llega a pensar: darlo por mudo lo devolvía a la versión anterior."""
        from gestor_modelos import carga
        for mensaje, contesta in (({"content": "OK"}, True), ({"content": None, "reasoning_content": "The user"}, True),
                                  ({"content": "", "reasoning": "Voy a"}, True), ({"content": " "}, False), ({}, False)):
            with self.subTest(mensaje):
                self.assertEqual(bool(carga.texto_generado({"choices": [{"message": mensaje}]})), contesta)
        self.assertFalse(carga.texto_generado(None))

    def test_que_no_quepa_no_es_un_fallo_de_la_version(self):
        self.assertEqual(self.servicio(funciona=lambda: False, espera="no cabe"), ["1.9.2"])
        self.assertEqual((sa.enlace("actual"), self.fallo()), ("1.9.2", None))

    def test_el_gestor_y_la_orden_de_encender_lo_usan(self):
        """Los dos que encienden un servicio: si con la activa no arranca, lo intentan con la anterior."""
        from gestor_modelos import convivencia
        spec = {"motor": "splash", "servicio": "x.modelo.demo"}
        servidor, control = cargar("mcode-servidor"), cargar("modelos-control")
        fabrica = next(c for c in vars(servidor).values() if isinstance(c, type) and hasattr(c, "_con_el_motor_anterior"))
        gestor = object.__new__(fabrica)
        gestor._encender_dedicado = lambda *_a, reiniciar: (reiniciar and sa.enlace("actual") == "1.9.1", "")
        for nombre, intenta in (("gestor", lambda: gestor._con_el_motor_anterior("demo", spec, 8812, "/health", 0.0)),
                                ("orden", lambda: control._con_el_motor_anterior("demo", spec, 0.0))):
            with (self.subTest(nombre), mock.patch.object(control.servicio_launchd, "encender", return_value=(0, "")),
                  mock.patch.object(control, "_esperar_activo", lambda *_: None if sa.enlace("actual") == "1.9.1" else "no")):
                self.pasada("1.9.2")
                with mock.patch.object(convivencia, "espera_desde", return_value="no cabe"):
                    self.assertFalse(intenta())
                with mock.patch.object(convivencia, "espera_desde", return_value=None):
                    self.assertTrue(intenta())
                self.assertEqual(sa.enlace("actual"), "1.9.1")

    def test_un_servidor_en_marcha_se_recarga_solo_si_es_de_otra_version(self):
        orden = f"{os.path.realpath(sa.RAIZ)}/{{}}/splash/python/bin/python3 -m server.server --port 8812"
        self.assertFalse(sa.con_otra_version(orden.format("1.9.1")))
        self.pasada("1.9.2")
        self.assertTrue(sa.con_otra_version(orden.format("1.9.1")))
        self.assertFalse(sa.con_otra_version(orden.format("1.9.2")))
        self.assertFalse(sa.con_otra_version("/otro/motor --port 8811"))


class TestNadaLoRetiene(Base):
    """Falla si alguien vuelve a poner Splash en una lista de frenos."""

    def frenar(self):
        """Todo lo que dejaron guardado las versiones anteriores de Brida."""
        util.guardar_json(motores.MALOS, {"splash": ["1.9.1", {
            "version": "1.9.2", "motivo": "aviso", "fecha": "2026-12-08T00:00:00Z", "backend": "x", "causa": "cve",
            "cve": ["CVE-2026-0001"]}]})
        util.guardar_json(str(self.raiz / ".corregidas.json"), ["1.7.7"])
        util.guardar_json(str(self.raiz / ".bloqueo.json"), {"activo": True, "motivo": "sin corrección confirmada"})
        util.guardar_json(decisiones_motores.ARCHIVO, {"splash": {"1.9.1": {
            "causa": "bloqueo", "motivo": "x", "cves": [], "fecha": "2026-12-08T00:00:00Z"}}})
        motores_prueba.anotar_estado("splash", resultado="bloqueado: #735 cerrado como completado", instalada="1.9.1")

    def test_el_registro_no_lo_bloquea_ni_lo_fija(self):
        ficha = motores.registro()["splash"]
        self.assertIn("splash", motores.SIN_FRENOS)
        self.assertFalse(ficha.get("bloqueo") or ficha.get("retirado"))
        self.assertEqual({"version_fijada", "congelada", "fijacion"} & set(ficha["origen"]), set())
        self.assertFalse(motores.esta_fijado(ficha))
        self.assertIsNone(motores.motivo_sin_automatico("splash"))

    def test_aunque_vuelva_un_bloqueo_al_registro_no_cuenta(self):
        self.en_disco("1.9.2", actual="1.9.2")
        ficha = {**motores.registro()["splash"], "bloqueo": {"motivo": "una incidencia abierta"}}
        self.assertIsNone(motores.bloqueo_vigente("splash", ficha))

    def test_los_frenos_guardados_por_una_brida_anterior_dejan_de_contar(self):
        self.en_disco("1.9.1", actual="1.9.1")
        self.frenar()
        self.assertEqual((motores.vetos("splash"), motores.frenos("splash")), ({}, []))
        self.assertIsNone(motores.veto_vigente("splash", "1.9.2"))
        self.assertIsNone(motores.version_frenada("splash", "1.9.2"))
        self.assertFalse(motores.activa_autorizada("splash"))
        self.assertTrue(motores.binario("splash"))
        self.assertTrue(self.toca())   # lo retenido no espera a la próxima vez que toque mirar
        self.pasada("1.9.2")
        self.assertEqual(sa.enlace("actual"), "1.9.2")

    def test_ni_un_archivo_de_vetos_ilegible(self):
        self.en_disco("1.9.1", actual="1.9.1")
        Path(motores.MALOS).write_text("{", encoding="utf-8")
        self.assertIsNone(motores.veto_vigente("splash", "1.9.2"))
        self.assertTrue(motores.binario("splash"))

    def test_nadie_puede_volver_a_vetarlo(self):
        for causa in motores.CAUSAS_VETO:
            motores.vetar_version("splash", "1.9.2", "x", causa=causa)
        self.assertEqual(motores.vetos("splash"), {})
        self.assertNotIn("splash", util.leer_json(motores.MALOS, {}) or {})

    def test_el_servidor_enciende_cualquier_version_instalada(self):
        self.en_disco("1.9.2")
        self.frenar()
        servidor = cargar("mcode-servidor")
        fabrica = next(c for c in vars(servidor).values() if isinstance(c, type) and hasattr(c, "comando_backend"))
        gestor = object.__new__(fabrica)
        gestor.catalogo = {}
        spec = {"motor": "splash", "modelo_hf": "x/y", "revision": "a" * 40, "draft": "x", "datos": str(self.raiz / "datos"),
                "binario": sa.python_de("1.9.2")}
        self.assertIn("serve", gestor.comando_backend("demo", spec, 1))

    def test_la_pasada_por_elementos_no_espera_a_que_el_mac_este_libre(self):
        self.en_disco("1.9.1", actual="1.9.1")
        lanzadas = []
        def no_debe(*_a, **_k):
            raise AssertionError("no hay nada a lo que esperar")
        col = {"version_mantenida": lambda _i: sa.enlace("actual"), "motor_en_uso": no_debe, "hay_sitio": no_debe,
               "ejecutar_mantenedor": lambda orden: lanzadas.append(orden) or (0, "al día")}
        libre = lambda *_: {"canal": "estable", "automatico": True, "actualizado": None}  # noqa: E731
        fila = mantenedores.atender_motor("splash", col=col, politica=libre, ahora=2e9)
        self.assertEqual((fila["estado"], lanzadas), ("al_dia", [("splash-actualizar",)]))

    # ── cuándo se lanza ──
    def toca(self, politica=None, ahora=None, **opciones):
        from gestor_modelos import actualizaciones_elemento as ae
        lanzadas = []
        Path(sa.INTENTO).unlink(missing_ok=True)
        with mock.patch.object(ae, "_politica_de", return_value=politica or {
                "canal": "estable", "automatico": True, "actualizado": None}):
            hecho = sa.quizas_actualizar(ahora=ahora, lanzar=lambda orden, **_k: lanzadas.append(orden), **opciones)
            self.assertFalse(sa.quizas_actualizar(ahora=ahora, lanzar=lambda *_a, **_k: self.fail("dos a la vez")))
        self.assertEqual(hecho, bool(lanzadas))
        return hecho

    def test_el_vigilante_lo_lanza_y_retira_lo_que_aviso_una_brida_anterior(self):
        vigilante = cargar("modelos-vigilante")
        estado = {"avisos": {"splash:mitigacion:1.9.2": {"texto": "x"}, "disco": {"texto": "y"}}}
        with mock.patch.object(sa, "quizas_actualizar", return_value=True) as lanza, \
                mock.patch.object(vigilante, "log"):
            vigilante.vigilar_splash(estado, {})
        lanza.assert_called_once_with(por_recargar=False)
        self.assertEqual(list(estado["avisos"]), ["disco"])

    def test_se_lanza_en_un_mac_nuevo_y_no_se_repite_en_un_rato(self):
        self.assertTrue(self.toca())
        motores_prueba.anotar_estado("splash", resultado="al día: 1.9.2")
        self.assertFalse(self.toca())
        self.assertTrue(self.toca(por_recargar=True))   # un modelo que nadie usa sigue con otra versión

    def test_solo_lo_para_lo_que_decide_la_persona(self):
        self.assertFalse(self.toca({"canal": "fijado", "automatico": True, "actualizado": None}))
        self.assertFalse(self.toca({"canal": "estable", "automatico": False, "actualizado": None}))
        motores_desinstalados.anotar("splash", estado=motores_desinstalados.HECHO)
        self.assertFalse(self.toca())
        Path(motores_desinstalados.ARCHIVO).unlink()
        self.assertTrue(self.toca())


class TestResponde(unittest.TestCase):
    """La prueba con los modelos de la persona: qué cuenta como que la versión nueva no sirve."""

    BIEN = {"ok": True, "aplazada": False, "motivo": "", "vision": prueba_vision.APTO, "decode": 50.0, "ttft": 0.5}

    def responde(self, nueva, activa=None, modelos=("demo",), sitio=(True, "")):
        from gestor_modelos import humo_motores
        medidas = []

        def medir(modelo, _spec, _motor, binario, *, como_en_uso):
            self.assertTrue(como_en_uso)
            medidas.append((modelo, binario))
            return {**self.BIEN, **((nueva if binario == "nuevo" else activa) or {})}

        with (mock.patch.object(paridad_motores, "medir", medir),
              mock.patch.object(humo_motores, "_hay_sitio", return_value=sitio),
              mock.patch.object(motores_prueba, "modelos_con_motor", return_value=[(m, {"nombre": m}) for m in modelos]),
              mock.patch.object(motores_prueba, "_con_turno", lambda _n: lambda f: f)):
            return paridad_motores.responde("splash", "nuevo", "activo")[0], medidas

    def test_se_prueba_con_todos_y_solo_se_mira_la_activa_si_algo_falla(self):
        self.assertEqual(self.responde({}, modelos=("a", "b")), ("ok", [("a", "nuevo"), ("b", "nuevo")]))

    def test_no_contestar_o_dejar_de_ver_imagenes_es_un_fallo(self):
        self.assertEqual(self.responde({"ok": False})[0], "fallo")
        self.assertEqual(self.responde({"vision": prueba_vision.NO_APTO})[0], "fallo")

    def test_ir_mas_lenta_o_fallar_igual_que_la_activa_no_lo_es(self):
        self.assertEqual(self.responde({"decode": 5.0, "ttft": 9.0})[0], "ok")
        self.assertEqual(self.responde({"ok": False}, {"ok": False})[0], "ok")
        self.assertEqual(self.responde({"vision": prueba_vision.NO_APTO}, {"vision": prueba_vision.NO_APTO})[0], "ok")

    def test_sin_sitio_no_se_enciende_nada(self):
        self.assertEqual(self.responde({}, sitio=(False, "hay modelos respondiendo")), ("aplazada", []))

    def test_arranca_con_su_contexto_y_sin_tocar_sus_caches(self):
        from gestor_modelos import comparativa_motores
        visto = {}

        def medir_motor(_modelo, spec, motor, **opciones):
            visto.update(opciones, datos=spec["motores"][motor]["datos"])
            self.assertTrue(os.path.isdir(visto["datos"]))
            return {"estado": "medido", "celdas": {}, "vision": {"estado": prueba_vision.APTO}}

        with mock.patch.object(comparativa_motores, "medir_motor", medir_motor):
            medida = paridad_motores.medir("demo", {"motores": {"splash": {"contexto": 524288, "datos": "/los/suyos"}}},
                                           "splash", "nuevo", como_en_uso=True)
        self.assertEqual((visto["contexto"], medida["vision"]), (524288, prueba_vision.APTO))
        self.assertNotEqual(visto["datos"], "/los/suyos")
        self.assertFalse(os.path.exists(visto["datos"]))
        spec = comparativa_motores._spec_motor({"contexto_max": 8192}, "demo", "splash", "mtp", (4096,), (), 524288)
        self.assertEqual(spec["contexto"], 524288)


if __name__ == "__main__":
    unittest.main()
