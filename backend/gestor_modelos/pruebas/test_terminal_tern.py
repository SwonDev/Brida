# portabilidad: fixture sintético — publicaciones y programas inventados en una carpeta temporal
"""Tern y OMP se instalan solos desde lo que publican, comprobados, y lo que ya tiene la persona no se toca."""
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import subprocess
import tempfile
import unittest
import urllib.error
import zipfile
from pathlib import Path
from unittest import mock

from gestor_modelos import (agentes_brida, app_api, base, base_instalacion as bi, cliente_github, espacio, motores,
                            pieza_publicada, procesos, programa_omp, rutas, terminal_tern)
from gestor_modelos.pruebas import _parches_motores as parches_motores

# Las de verdad: las pruebas las sustituyen.
FIRMADA = pieza_publicada.firmada
ASEGURAR_GESTOR = programa_omp._asegurar_gestor


class CasaNueva(unittest.TestCase):
    """Un Mac sin Tern ni OMP y dos repositorios que publican una versión posterior a la fijada."""

    def setUp(self):
        self.casa = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="tern-", dir=os.environ["GESTOR_PRUEBA_RAIZ"])))
        self.ajustes = self.casa / "Library/Application Support/Tern"
        self.app = self.casa / "Applications/Tern.app"
        self.publicadas: dict[str, dict] = {}
        self.filas = {i: dict(next(f for f in base.cargar_manifiesto()["componentes"] if f["id"] == i)) for i in bi.PUBLICADAS}
        for ident in self.filas:
            self.filas[ident]["actualizacion"] = {"version_url": f"api:{ident}", "paquete": f"file://{self.casa}/{ident}.git"}
        self.publicar_tern("9.0.0")
        self.publicar_omp("99.1.0")
        for objeto, nombre, valor in (
            (rutas, "H", str(self.casa)), (rutas, "home_ajeno", lambda: True),
            (terminal_tern, "AJUSTES", str(self.ajustes)), (terminal_tern, "_REGISTRO", str(self.casa / "estado/tern.json")),
            (programa_omp, "DE_TERN", str(self.ajustes / "omp")),
            (programa_omp, "DE_SU_INSTALADOR", str(self.casa / ".local/bin/omp")),
            (bi, "_publicada", lambda pieza: self.filas[pieza]), (cliente_github, "obtener", self.obtener),
            (pieza_publicada, "firmada", lambda *_: True), (programa_omp, "_asegurar_gestor", mock.Mock()),
        ):
            self.enterContext(mock.patch.object(objeto, nombre, valor))
        self.traza = self.casa / "traza"
        ordenes = self.casa / "ordenes"
        ordenes.mkdir()
        # Como la de verdad, la primera vez encuentra ya el ajuste que evita el asistente de OMP.
        (ordenes / "omp-modelos").write_text(f'#!/bin/sh\ncat "{self.casa}/.omp/agent/config.yml" >> "{self.traza}"\n', encoding="utf-8")
        (ordenes / "omp-modelos").chmod(0o755)
        self.enterContext(mock.patch.dict(os.environ, {"GESTOR_BIN": str(ordenes)}))

    def obtener(self, url: str) -> dict:
        return self.publicadas[url.removeprefix("api:")]

    def _publicacion(self, ident: str, version: str, nombre: str, archivo: Path) -> None:
        datos = archivo.read_bytes()
        self.publicadas[ident] = {"tag_name": f"v{version}", "draft": False, "prerelease": False, "assets": [{
            "name": nombre, "size": len(datos), "digest": f"sha256:{hashlib.sha256(datos).hexdigest()}",
            "browser_download_url": f"file://{archivo}"}]}

    def _archivo(self, ident: str, version: str, nombre: str) -> Path:
        archivo = self.casa / ident / "releases/download" / f"v{version}" / nombre
        archivo.parent.mkdir(parents=True, exist_ok=True)
        return archivo

    def publicar_tern(self, version: str, *, lleva: str | None = None) -> None:
        nombre = f"Tern-{version}-macos-arm64.zip"
        archivo = self._archivo("tern", version, nombre)
        with zipfile.ZipFile(archivo, "w") as z:
            z.writestr("Tern.app/Contents/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": "so.stencil.tern", "CFBundleShortVersionString": lleva or version}))
        self._publicacion("tern", version, nombre, archivo)

    def publicar_omp(self, version: str, *, dice: str | None = None) -> None:
        archivo = self._archivo("omp", version, "omp-darwin-arm64")
        archivo.write_text(f"#!/bin/sh\necho omp/{dice or version}\n", encoding="utf-8")
        self._publicacion("omp", version, "omp-darwin-arm64", archivo)

    def tern_de_la_persona(self) -> None:
        (self.app / "Contents").mkdir(parents=True)
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "so.stencil.tern", "CFBundleShortVersionString": "1.0.1"}))

    def pedir(self, *orden: str) -> dict:
        return app_api._despachar_sin_operacion(["base", *orden, "--json"], None)

    def error(self, pieza: str) -> str:
        r = self.pedir("instalar", pieza)
        self.assertEqual(r["estado"], "error", r)
        self.assertTrue(r["error"]["mensaje"])
        return r["error"]["codigo"]

    def pieza(self, ident: str) -> dict:
        with mock.patch.object(rutas, "herramientas_desarrollo", return_value=True):
            return next(p for p in self.pedir("piezas")["piezas"] if p["id"] == ident)

    def sin_restos(self) -> None:
        self.assertFalse((self.casa / "Applications/.brida-tern").exists())
        self.assertFalse((self.casa / "Library/Caches/Brida/piezas/tern").exists())
        self.assertFalse((self.casa / "Library/Caches/Brida/piezas/omp").exists())


class Tern(CasaNueva):
    def test_se_instala_la_ultima_y_la_segunda_vez_no_descarga(self):
        self.assertEqual((self.pieza("tern")["instalada"], self.pieza("tern")["retirada"]), (False, False))
        self.assertEqual(self.pedir("instalar", "tern")["resultado"], "instalada")
        pieza = self.pieza("tern")
        self.assertEqual((pieza["instalada"], pieza["version"], pieza["ruta"]), (True, "9.0.0", str(self.app)))
        with parches_motores.parchear(motores, "_descargar", side_effect=AssertionError("ya estaba")):
            self.assertEqual(self.pedir("instalar", "tern")["resultado"], "ya_estaba")
        self.sin_restos()

    def test_sin_respuesta_de_github_vale_la_fijada_y_nunca_una_anterior(self):
        fila = self.filas["tern"]
        fijada = (fila["version_fijada"], fila["origen"], fila["sha256"], fila["bytes"])
        def elegida():
            p = pieza_publicada.ultima(fila, terminal_tern.ARCHIVO)
            return p.version, p.url, p.sha256, p.bytes
        self.assertEqual(elegida()[0], "9.0.0")
        buena = json.dumps(self.publicadas["tern"])
        for cambio in (lambda d: d.update(prerelease=True), lambda d: d.update(draft=True), lambda d: d.update(tag_name="v0.9.0"),
                       lambda d: d["assets"][0].update(digest=None), lambda d: d["assets"][0].update(name="Tern-9.0.0-macos-x86_64.zip"),
                       lambda d: d["assets"][0].update(browser_download_url="https://ejemplo.invalid/tern.zip"), lambda d: d.clear()):
            self.publicadas["tern"] = json.loads(buena)
            cambio(self.publicadas["tern"])
            self.assertEqual(elegida(), fijada)
        for fallo in (urllib.error.URLError("sin red"), cliente_github.LimiteAgotado(0)):
            with mock.patch.object(cliente_github, "obtener", side_effect=fallo):
                self.assertEqual(elegida(), fijada)

    def test_lo_que_no_cuadra_no_se_instala_ni_deja_ajustes(self):
        def suma(): self.publicadas["tern"]["assets"][0]["digest"] = "sha256:" + "0" * 64
        def version(): self.publicar_tern("9.0.0", lleva="8.0.0")
        for estropear in (suma, version):
            self.publicar_tern("9.0.0")
            estropear()
            self.assertEqual(self.error("tern"), "no_valida")
        self.publicar_tern("9.0.0")
        with mock.patch.object(pieza_publicada, "firmada", return_value=False) as firmada:
            self.assertEqual(self.error("tern"), "no_valida")
        self.assertEqual(firmada.call_args.args[1:], ("so.stencil.tern", "VTLHGQC72S"))
        with parches_motores.parchear(motores, "_descargar", side_effect=urllib.error.URLError("sin red")):
            self.assertEqual(self.error("tern"), "red")
        with mock.patch.object(espacio.shutil, "disk_usage", return_value=mock.Mock(free=10)):
            self.assertEqual(self.error("tern"), "espacio")
        self.assertFalse(self.app.exists() or self.ajustes.exists())
        self.sin_restos()
        self.assertEqual(self.pedir("instalar", "tern")["resultado"], "instalada")   # reintentar basta

    def test_la_firma_de_otro_no_vale(self):
        app = self.casa / "Falsa.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "so.stencil.tern", "CFBundleExecutable": "tern"}))
        ejecutable = app / "Contents/MacOS/tern"
        ejecutable.write_text("#!/bin/sh\n", encoding="utf-8")
        ejecutable.chmod(0o755)
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(app)], check=True, capture_output=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)], check=True, capture_output=True)
        self.assertFalse(FIRMADA(str(app), "so.stencil.tern", "VTLHGQC72S"))
        # Una firma de verdad de otro equipo no se puede hacer aquí: se comprueba qué se le exige a codesign.
        with mock.patch.object(pieza_publicada.subprocess, "run", return_value=mock.Mock(returncode=0)) as run:
            self.assertTrue(FIRMADA(str(app), "so.stencil.tern", "VTLHGQC72S"))
            self.assertTrue(FIRMADA(str(ejecutable), "omp-darwin-arm64", "VTLHGQC72S"))
        de_app, suelto = (llamada.args[0] for llamada in run.call_args_list)
        self.assertEqual(de_app[-2], '=identifier "so.stencil.tern" and anchor apple generic and certificate leaf[subject.OU] = '
                                     '"VTLHGQC72S" and notarized')
        self.assertIn("--deep", de_app)
        self.assertIn("--check-notarization", suelto)

    def test_se_configura_una_vez_en_el_idioma_de_brida(self):
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_PERSONA": "zh-Hans"}):
            self.pedir("instalar", "tern")
        self.assertEqual(json.loads((self.ajustes / "settings.json").read_text(encoding="utf-8")), {
            "language": "zh-Hans", "agent_command": "omp", "auto_update": True, "crash_reports": False})
        self.assertEqual(sorted(os.listdir(self.ajustes)), ["permissions-offered", "settings.json", "welcomed"])
        self.assertTrue(terminal_tern.lo_configuro_brida())

    def test_el_tern_de_la_persona_no_cambia(self):
        self.tern_de_la_persona()
        self.ajustes.mkdir(parents=True)
        (self.ajustes / "settings.json").write_text('{"theme": "mio"}', encoding="utf-8")
        antes = {p: p.read_bytes() for p in self.casa.rglob("*") if p.is_file()}
        self.assertEqual(self.pedir("instalar", "tern")["resultado"], "ya_estaba")
        self.pedir("instalar", "omp")
        self.assertEqual({p: p.read_bytes() for p in antes}, antes)
        self.assertEqual(sorted(os.listdir(self.ajustes)), ["settings.json"])
        self.assertFalse(terminal_tern.lo_configuro_brida())

    def test_en_otra_carpeta_solo_vale_el_que_firma_su_autor(self):
        self.tern_de_la_persona()
        fuera = self.casa / "descargas/Tern.app"
        fuera.parent.mkdir()
        self.app.rename(fuera)
        with mock.patch.object(terminal_tern, "_en_otra_carpeta", lambda: [str(fuera)]):
            self.assertEqual(terminal_tern.localizar(), str(fuera))
            with mock.patch.object(pieza_publicada, "firmada", FIRMADA):
                self.assertIsNone(terminal_tern.localizar())

    def test_los_ajustes_de_un_tern_anterior_se_respetan(self):
        self.ajustes.mkdir(parents=True)
        self.pedir("instalar", "tern")
        self.assertEqual(os.listdir(self.ajustes), [])

    def test_quitado_por_la_persona_solo_vuelve_si_lo_pide(self):
        self.tern_de_la_persona()
        self.assertFalse(self.pieza("tern")["retirada"])
        self.app.rename(self.casa / "papelera")
        self.assertTrue(self.pieza("tern")["retirada"])
        self.assertEqual(self.pedir("instalar", "tern")["resultado"], "instalada")
        self.assertFalse(self.pieza("tern")["retirada"])

    def test_piezas_cuenta_lo_que_lleva_la_descarga(self):
        self.assertIsNone(self.pieza("tern")["bajados"])
        vistos = []
        def a_medias(url, destino, suma, tamano):
            Path(destino).write_bytes(b"x" * 7)
            vistos.append(self.pieza("tern")["bajados"])
            raise urllib.error.URLError("cortada")
        with parches_motores.parchear(motores, "_descargar", a_medias):
            self.assertEqual(self.error("tern"), "red")
        self.assertEqual((vistos, self.pieza("tern")["bajados"]), ([7], None))


class Omp(CasaNueva):
    def test_con_el_tern_de_brida_lo_mantiene_tern(self):
        self.pedir("instalar", "tern")
        self.assertEqual(self.pedir("instalar", "omp")["resultado"], "instalada")
        raiz = self.ajustes / "omp"
        self.assertEqual(os.readlink(raiz / "bin/omp"), "../versions/99.1.0")
        self.assertEqual(json.loads((raiz / "manager.json").read_text()), {"manager": "tern", "name": "Tern"})
        estado = json.loads((raiz / "state.json").read_text())
        self.assertEqual((estado["managed"], estado["installed"]["version"]), (True, "99.1.0"))
        self.assertEqual(estado["installed"]["sha256"], hashlib.sha256((raiz / "versions/99.1.0").read_bytes()).hexdigest())
        self.assertEqual(programa_omp.localizar(), str(raiz / "bin/omp"))
        self.assertEqual(self.pedir("instalar", "omp")["resultado"], "ya_estaba")
        self.sin_restos()

    def test_sin_el_tern_de_brida_va_donde_lo_deja_su_instalador(self):
        self.pedir("instalar", "omp")
        self.assertEqual(self.pieza("omp")["ruta"], str(self.casa / ".local/bin/omp"))
        self.assertFalse(self.ajustes.exists())

    def test_el_de_la_persona_se_usa_tal_cual(self):
        suyo = self.casa / ".bun/bin/omp"
        suyo.parent.mkdir(parents=True)
        suyo.write_text("#!/bin/sh\n", encoding="utf-8")
        suyo.chmod(0o755)
        with parches_motores.parchear(motores, "_descargar", side_effect=AssertionError("ya tiene uno")):
            self.assertEqual(self.pedir("instalar", "omp")["resultado"], "ya_estaba")
        self.assertEqual(self.pieza("omp")["ruta"], str(suyo))

    def test_lo_que_no_cuadra_no_se_instala(self):
        self.publicar_omp("99.1.0", dice="98.0.0")
        self.assertEqual(self.error("omp"), "no_valida")
        self.publicar_omp("99.1.0")
        with mock.patch.object(pieza_publicada, "firmada", return_value=False) as firmada:
            self.assertEqual(self.error("omp"), "no_valida")
        self.assertEqual(firmada.call_args.args[1:], ("omp-darwin-arm64", "VTLHGQC72S"))
        roto = self.casa / ".local/bin/omp"
        roto.parent.mkdir(parents=True)
        roto.symlink_to("no-existe")
        self.assertEqual(self.error("omp"), "ocupada")
        self.assertEqual(os.readlink(roto), "no-existe")
        self.sin_restos()

    def test_al_instalarlo_queda_listo_para_conversar_aunque_aun_no_haya_modelos(self):
        self.pedir("instalar", "omp")
        config = self.casa / ".omp/agent/config.yml"
        self.assertEqual(config.read_text(encoding="utf-8"), "startup:\n  setupWizard: false\n")
        self.assertEqual(config.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.traza.read_text(encoding="utf-8"), config.read_text(encoding="utf-8"))
        programa_omp._asegurar_gestor.assert_called_once_with()

    def test_la_configuracion_de_un_omp_ya_usado_no_se_toca(self):
        agente = self.casa / ".omp/agent"
        agente.mkdir(parents=True)
        (agente / "agent.db").touch()
        self.pedir("instalar", "omp")
        self.assertEqual(os.listdir(agente), ["agent.db"])
        (agente / "config.yml").write_text("theme: mio\n", encoding="utf-8")
        programa_omp._estrenar(str(agente))
        self.assertEqual((agente / "config.yml").read_text(encoding="utf-8"), "theme: mio\n")

    def test_sin_gestor_se_instala_pero_no_se_abre(self):
        with mock.patch.object(programa_omp, "_asegurar_gestor", side_effect=pieza_publicada.ErrorPieza("sin_gestor", "omp")):
            self.assertEqual(self.pedir("instalar", "omp")["resultado"], "instalada")
            self.assertEqual(self.pedir("preparar", "omp")["error"]["codigo"], "sin_gestor")
        r = self.pedir("preparar", "omp")
        self.assertEqual((r["estado"], r["ejecutable"]), ("ok", str(self.casa / ".local/bin/omp")))

    def test_preparar_sin_omp_o_sin_modelos_lo_dice(self):
        self.assertEqual(self.pedir("preparar", "omp")["error"]["codigo"], "falta_programa")
        self.pedir("instalar", "omp")
        (self.casa / "ordenes/omp-modelos").write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
        self.assertEqual(self.pedir("preparar", "omp")["error"]["codigo"], "sin_modelos")

    def test_unos_modelos_que_no_se_pueden_ampliar_tienen_su_propio_aviso(self):
        self.pedir("instalar", "omp")
        agente = self.casa / ".omp/agent"
        (self.casa / "ordenes/omp-modelos").unlink()
        (self.casa / "ordenes/omp-modelos").symlink_to(Path(rutas.__file__).parents[1] / "bin/omp-modelos")
        catalogo = self.casa / ".minimax/modelos-locales.json"
        catalogo.parent.mkdir()
        catalogo.write_text('{"inventado": {"contexto": 4096}}', encoding="utf-8")
        (agente / "brida-estreno").unlink()
        self.enterContext(mock.patch.dict(os.environ, {"HOME": str(self.casa)}))
        for nombre, texto, codigo in (("models.yml", "providers: {empresa: {apiKey: INVENTADA}}\n", "modelos_a_mano"),
                                      ("models.yaml", "providers: {}\n", "modelos_a_mano"),
                                      ("models.json", "{}", "modelos_antiguos")):
            (agente / nombre).write_text(texto, encoding="utf-8")
            avisos = set()
            for idioma in ("es", "en", "zh-Hans"):
                with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": idioma}):
                    error = self.pedir("preparar", "omp")["error"]
                self.assertEqual(error["codigo"], codigo)
                self.assertIn(f"~/.omp/agent/{nombre}", error["mensaje"])
                avisos.add(error["mensaje"])
            self.assertEqual(len(avisos), 3)
            self.assertEqual((agente / nombre).read_text(encoding="utf-8"), texto)
            (agente / nombre).unlink()

    def test_piezas_dice_lo_que_ocupan_ya_puestos(self):
        for ident, veces in (("tern", 3), ("omp", 1)):
            self.assertEqual(self.pieza(ident)["ocupa"], veces * self.pieza(ident)["bytes"])

    def test_el_gestor_arranca_con_su_tarea_y_si_no_para_esta_vez(self):
        for tarea, respuestas, abre in ((None, [None, {}], True), ({"resultado": "actualizada"}, [None, {}], False),
                                        ({"resultado": "error"}, [None, None, {}], True), (None, [{}], False)):
            with self.subTest(tarea=tarea, respuestas=respuestas), \
                    mock.patch.object(agentes_brida, "anadir", return_value=tarea) as anadir, \
                    mock.patch.object(procesos, "http_json", side_effect=respuestas), \
                    mock.patch.object(programa_omp, "ESPERA_GESTOR_S", 0), \
                    mock.patch.object(programa_omp.subprocess, "Popen") as popen:
                ASEGURAR_GESTOR()
                self.assertEqual(popen.call_count, int(abre))
                self.assertEqual(anadir.call_count, int(respuestas != [{}]))
        self.assertEqual(anadir.call_args_list, [])
        with mock.patch.object(agentes_brida, "anadir", return_value={"resultado": "error"}), \
                mock.patch.object(procesos, "http_json", return_value=None), mock.patch.object(programa_omp, "ESPERA_GESTOR_S", 0), \
                mock.patch.object(programa_omp.subprocess, "Popen") as popen, self.assertRaises(pieza_publicada.ErrorPieza) as fallo:
            ASEGURAR_GESTOR()
        self.assertEqual(popen.call_args.args[0][1:], ["--instancia", "omp"])
        self.assertEqual(fallo.exception.codigo, "sin_gestor")

    def test_solo_se_prepara_omp(self):
        with self.assertRaises(ValueError):
            bi.despachar(["base", "preparar", "tern", "--json"])


if __name__ == "__main__":
    unittest.main()
