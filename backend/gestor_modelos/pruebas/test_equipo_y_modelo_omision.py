# portabilidad: fixture sintético — alias de equipo y modelos inventados
"""El segundo equipo sale de la configuración y el modelo por omisión, del catálogo instalado."""
from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import (actualizar_modelo, agente, ejecutar_plan, equipo_remoto, estado,  # noqa: E402
                            mantenimiento_app, medidas, modelo_omision, rutas, vlm_servicio)
from gestor_modelos.pruebas import _parches_motores as parches_motores

AQUI = "harnesses locales"
CATALOGO = {"inventado-3b": {"pesos_gib": 2.5, "contexto": 4096, "vision": True, "compartido": {"puerto": 18811}},
            "inventado-9b": {"pesos_gib": 9, "contexto": 4096, "compartido": {"puerto": 18812}},
            "repetido": {"pesos_gib": 90, "contexto": 4096, "ambiguo": True}}


def orden(nombre: str):
    """El módulo de una orden de `bin`, sin ejecutarla."""
    cargador = importlib.machinery.SourceFileLoader(nombre.replace("-", "_") + "_prueba", os.path.join(LIB, "bin", nombre))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


class Temporal(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.carpeta = Path(carpeta.name)

    def parchear(self, objeto, atributo, valor):
        p = parches_motores.parchear(objeto, atributo, valor)
        p.start()
        self.addCleanup(p.stop)


class TestEquipoRemoto(Temporal):
    def setUp(self):
        super().setUp()
        self.conf = self.carpeta / "sincronizar-remoto"
        self.parchear(equipo_remoto, "CONFIG", str(self.conf))

    def test_solo_la_primera_linea_con_un_alias_valido_es_un_equipo(self):
        self.assertIsNone(equipo_remoto.nombre())
        for contenido, esperado in ((b"  equipo-1.local \t\nsegunda\n", "equipo-1.local"), (b" \t \n", None),
                                    (b"-oProxyCommand=x\n", None), (b"equipo remoto\n", None), (b"equipo;rm\n", None),
                                    ("ñu\n".encode(), None)):
            self.conf.write_bytes(contenido)
            self.assertEqual(equipo_remoto.nombre(), esperado, contenido)

    def test_los_destinos_solo_incluyen_un_segundo_equipo_si_esta_configurado(self):
        def destinos():
            pendientes = mantenimiento_app._declaracion("probar_pendientes")
            return [ejecutar_plan.propagacion_desconocida()["destinos"],
                    actualizar_modelo._propagacion_desconocida()["destinos"],
                    pendientes["propagacion"]["destinos"], pendientes["red"]["proveedores"]]

        self.assertEqual(destinos(), [[AQUI]] * 4)
        self.assertIn(f"propagación a {AQUI} sin señal", mantenimiento_app._efectos_pendientes()[2])
        self.conf.write_text("taller\n", encoding="utf-8")
        self.assertEqual(destinos(), [[AQUI, "taller"]] * 4)
        self.assertIn(f"propagación a {AQUI} y taller sin señal", mantenimiento_app._efectos_pendientes()[2])

    def test_su_instancia_se_llama_como_el_equipo_o_con_un_nombre_generico(self):
        for codigo, generico in (("es", "Equipo remoto"), ("en", "Remote computer"), ("zh-Hans", "远程设备")):
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}):
                self.assertEqual(estado.nombre_harness("studio"), generico)
        self.conf.write_text("taller\n", encoding="utf-8")
        self.assertEqual(estado.nombre_harness("studio"), "taller")
        self.assertEqual((estado.nombre_harness("omp"), estado.nombre_harness("otra")), ("OMP", "otra"))


class TestModeloPorOmision(Temporal):
    def setUp(self):
        super().setUp()
        self.catalogo = self.carpeta / "catalogo.json"
        self.parchear(rutas, "CATALOGO", str(self.catalogo))

    def publicar(self, catalogo: dict):
        self.catalogo.write_text(json.dumps(catalogo), encoding="utf-8")

    def test_gana_el_de_mas_peso_y_a_igual_peso_el_primero_por_id(self):
        self.assertEqual(modelo_omision.elegir(CATALOGO), "inventado-9b")
        self.assertEqual(modelo_omision.elegir(CATALOGO, vision=True), "inventado-3b")
        self.assertEqual(modelo_omision.elegir({"b": {}, "a": {"pesos_gib": True}, "roto": 3}), "a")
        self.assertIsNone(modelo_omision.elegir({}))

    def test_la_vision_sin_linea_base_conserva_el_modelo_instalado(self):
        self.assertIsNone(medidas.predeterminado_perfil("vision"))
        self.publicar({"modelos": CATALOGO})
        self.assertEqual(medidas.predeterminado_perfil("vision"), "inventado-3b")
        self.assertIsNone(medidas.predeterminado_perfil("texto"))

    def test_el_agente_prefiere_uno_cargado_y_si_no_el_de_por_omision(self):
        self.assertEqual(agente._elegir(), [])
        with agente._Modelo() as consulta:
            self.assertEqual((consulta.puerto, consulta.motivo), (None, "no hay ningún modelo instalado"))
        self.publicar(CATALOGO)
        with mock.patch.object(agente, "_encendido", lambda spec: False):
            self.assertEqual([ident for ident, _ in agente._elegir()], ["inventado-9b", "inventado-3b"])
        with mock.patch.object(agente, "_encendido", lambda spec: spec["puerto"] == 18811):
            self.assertEqual([ident for ident, _ in agente._elegir()], ["inventado-3b"])
        with mock.patch.object(agente, "_encendido", lambda spec: bool(spec.get("ambiguo"))):   # el único encendido no vale
            self.assertEqual([ident for ident, _ in agente._elegir()], ["inventado-9b", "inventado-3b"])

    def test_si_el_preferido_no_cabe_el_agente_prueba_con_el_siguiente(self):
        import motores_prueba as mp
        self.publicar({i: {**spec, "motor": "inventado"} for i, spec in CATALOGO.items()})
        for salidas, elegido, motivo in (([75, None], "inventado-3b", "^$"), ([75, 75], "inventado-3b", "no cabe"), ([1], "inventado-9b", "salió con 1")):
            procesos_ = [mock.Mock(returncode=codigo, poll=mock.Mock(return_value=codigo)) for codigo in salidas]
            with self.subTest(salidas), mock.patch.object(agente, "_encendido", lambda spec: False), \
                    mock.patch.object(agente, "_estado", lambda: {"modelos": []}), \
                    mock.patch.object(agente.subprocess, "Popen", side_effect=procesos_) as lanzar, \
                    mock.patch.object(agente.procesos, "http_json", return_value={"data": [1]}), \
                    mock.patch.object(mp, "TURNO", str(self.carpeta / "turno")), mock.patch.object(mp, "_puerto_libre", lambda: 18890), \
                    mock.patch.object(mp, "marcar"), mock.patch.object(mp, "desmarcar") as desmarcar, mock.patch.object(mp, "_apagar"):
                with agente._Modelo() as consulta:
                    self.assertEqual((consulta.modelo, consulta.puerto), (elegido, 18890 if None in salidas else None))
                    self.assertRegex(consulta.motivo, motivo)
                self.assertEqual(lanzar.call_count, len(salidas))
                self.assertEqual(desmarcar.call_count, len(salidas))

    def test_el_agente_no_sigue_probando_si_alguien_empieza_a_usar_un_modelo(self):
        import motores_prueba as mp
        self.publicar({i: {**spec, "motor": "inventado"} for i, spec in CATALOGO.items()})
        estados = [{"modelos": []}, {"modelos": [{"trabajando": True}]}]
        with mock.patch.object(agente, "_encendido", lambda spec: False), \
                mock.patch.object(agente, "_estado", side_effect=estados), \
                mock.patch.object(agente.subprocess, "Popen", return_value=mock.Mock(returncode=75, poll=lambda: 75)) as lanzar, \
                mock.patch.object(mp, "TURNO", str(self.carpeta / "turno")), mock.patch.object(mp, "_puerto_libre", lambda: 18890), \
                mock.patch.object(mp, "marcar"), mock.patch.object(mp, "desmarcar"), mock.patch.object(mp, "_apagar"):
            with agente._Modelo() as consulta:
                self.assertEqual((consulta.puerto, consulta.motivo), (None, "hay modelos respondiendo: no cargo otro ahora"))
        self.assertEqual(lanzar.call_count, 1)

    def test_el_chat_sin_modelos_no_propone_ninguno_y_lo_dice(self):
        with mock.patch.object(vlm_servicio, "modelos", list):
            self.assertIsNone(vlm_servicio._salida("parado")["defecto"])
            with self.assertRaisesRegex(ValueError, "ningún modelo instalado") as fallo, \
                    mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}):
                vlm_servicio._validar({"version_contrato": 1})
        self.assertEqual(fallo.exception.codigo, "recurso")

    def test_omp_recibe_un_modelo_instalado_solo_si_le_falta(self):
        omp = orden("omp-modelos")
        config = self.carpeta / ".omp/agent/config.yml"
        config.parent.mkdir(parents=True)
        for antes, catalogo, despues in (
                ("theme: oscuro\n", CATALOGO, "modelRoles:\n  default: local-mcode/inventado-9b\ntheme: oscuro\n"),
                ("modelRoles:\n  default: local-mcode/borrado\n", CATALOGO, "modelRoles:\n  default: local-mcode/inventado-9b\n"),
                ("modelRoles:\n  default: local-mcode/inventado-3b:low\n", CATALOGO, None),
                ("modelRoles:\n  default: otro/x\n", CATALOGO, None),
                ("theme: oscuro\n", {}, None)):
            config.write_text(antes, encoding="utf-8")
            with mock.patch.dict(os.environ, {"HOME": str(self.carpeta)}):
                omp.asegurar_por_defecto(catalogo)
            self.assertEqual(config.read_text(encoding="utf-8"), despues or antes)

    def test_sin_omp_en_este_mac_no_se_crea_su_carpeta(self):
        with mock.patch.dict(os.environ, {"HOME": str(self.carpeta)}):
            omp = orden("omp-modelos")
            self.publicar(CATALOGO)
            self.parchear(omp, "CATALOGO", str(self.catalogo))
            with mock.patch.object(sys, "argv", ["omp-modelos"]):
                self.assertEqual(omp.main(), 0)
                self.assertFalse((self.carpeta / ".omp").exists())
                (self.carpeta / ".omp/agent").mkdir(parents=True)
                self.assertEqual(omp.main(), 0)
            self.assertIn("- id: inventado-9b", (self.carpeta / ".omp/agent/models.yml").read_text(encoding="utf-8"))

    def omp_de_la_persona(self, archivos: dict[str, str], *, suyo: bool = True) -> tuple[Path, int]:
        """Pasa `omp-modelos` de verdad, dos veces, por un OMP con esos archivos, y mira si le pide a su programa cambiar algo."""
        casa = Path(tempfile.mkdtemp(dir=self.carpeta))
        agente = casa / ".omp/agent"
        agente.mkdir(parents=True)
        (casa / ".minimax").mkdir()
        (casa / ".minimax/modelos-locales.json").write_text(json.dumps(CATALOGO), encoding="utf-8")
        programa = casa / ".local/bin/omp"
        programa.parent.mkdir(parents=True)
        programa.write_text('#!/bin/sh\ntouch "$HOME/llamado"\n', encoding="utf-8")
        programa.chmod(0o755)
        for nombre, texto in archivos.items():
            (agente / nombre).write_text(texto, encoding="utf-8")
            (agente / nombre).chmod(0o600)
        for _ in range(2):
            with mock.patch.dict(os.environ, {"HOME": str(casa)}):
                omp = orden("omp-modelos")
                with mock.patch.object(sys, "argv", ["omp-modelos"]), contextlib.redirect_stderr(io.StringIO()):
                    salida = omp.main()
        self.assertEqual((casa / "llamado").exists(), not suyo, "solo se cambian los ajustes de un OMP que lleva Brida")
        return agente, salida

    def test_el_omp_de_la_persona_conserva_sus_proveedores_y_sus_ajustes(self):
        ajustes = "modelRoles:\n  default: empresa/grande\n  web: web/duckduckgo\ncompaction:\n  reserveTokens: 9000\n"
        suyos = "# míos\nproviders:\n    empresa:\n        apiKey: INVENTADA\n\nproviderIcons:\n    empresa: cpu\n"
        for nombre in ("models.yml", "models.yaml"):
            agente, salida = self.omp_de_la_persona({"config.yml": ajustes, nombre: suyos})
            self.assertEqual((salida, sorted(os.listdir(agente))), (0, sorted(["config.yml", nombre])))
            self.assertEqual((agente / "config.yml").read_text(encoding="utf-8"), ajustes)
            queda = (agente / nombre).read_text(encoding="utf-8")
            self.assertEqual(queda.count("    local-mcode:\n"), 1)
            self.assertIn("        - id: inventado-9b\n", queda)
            ini, fin = queda.index("    local-mcode:"), queda.index("    empresa:\n        apiKey")
            self.assertEqual(queda[:ini] + queda[fin:], suyos)
            self.assertEqual((agente / nombre).stat().st_mode & 0o777, 0o600)

    def test_un_omp_usado_sin_modelos_propios_conserva_sus_ajustes(self):
        for archivos in ({"config.yml": "theme: mio\n"}, {"agent.db": ""}):
            agente, salida = self.omp_de_la_persona(archivos)
            self.assertEqual(salida, 0)
            for nombre, texto in archivos.items():
                self.assertEqual((agente / nombre).read_text(encoding="utf-8"), texto)
            self.assertTrue((agente / "models.yml").read_text(encoding="utf-8").startswith("providers:\n  local-mcode:\n"))

    def test_el_omp_que_estreno_brida_se_ajusta_aunque_se_abriera_antes_de_tener_modelos(self):
        from gestor_modelos import programa_omp
        estrenado = self.carpeta / "estrenado"
        programa_omp._estrenar(str(estrenado))
        archivos = {p.name: p.read_text(encoding="utf-8") for p in estrenado.iterdir()}
        agente, salida = self.omp_de_la_persona({**archivos, "agent.db": ""}, suyo=False)
        self.assertEqual(salida, 0)
        self.assertIn("  default: local-mcode/inventado-9b\n", (agente / "config.yml").read_text(encoding="utf-8"))
        self.assertIn("GENERADO por", (agente / "models.yml").read_text(encoding="utf-8").splitlines()[0])

    def test_unos_modelos_escritos_de_otra_forma_no_se_tocan(self):
        for nombre, texto in (("models.yml", "providers: {empresa: {apiKey: INVENTADA}}\n"), ("models.json", "{}"),
                              ("models.yml", "a: b\n---\nc: d\n")):
            agente, salida = self.omp_de_la_persona({nombre: texto})
            self.assertEqual((salida, os.listdir(agente)), (3, [nombre]))
            self.assertEqual((agente / nombre).read_text(encoding="utf-8"), texto)

    def test_el_programa_de_omp_es_el_de_la_persona_antes_que_el_de_tern(self):
        with mock.patch.dict(os.environ, {"HOME": str(self.carpeta)}):
            omp = orden("omp-modelos")
        self.assertIsNone(omp.programa())
        for relativa in (".local/bin/omp", "Library/Application Support/Tern/omp/bin/omp", ".bun/bin/omp"):
            ruta = self.carpeta / relativa
            ruta.parent.mkdir(parents=True)
            ruta.write_text("#!/bin/sh\n", encoding="utf-8")
            ruta.chmod(0o755)
            self.assertEqual(omp.programa(), str(ruta))


if __name__ == "__main__":
    unittest.main()
