"""Esquema de mantenimiento y clasificación de motores.

Separa `version_fijada`, `canal`, `ultima_verificada` y `congelada` (con migración en memoria de las entradas
anteriores); valida la auditoría TIPOADA de los `actualizador` externos (fuente, versión, verificación, vuelta
atrás y responsable) con `garantias: insuficientes` cuando faltan verificación o vuelta atrás; el descarte
estructurado de `rvc`; fechas de calendario reales; y los negativos: canal desconocido, pin sin versión, canal
verificada sin semilla, congelación sin motivo/estructura, pre-release como verificada o como pin, fechas
imposibles, hash con formato inválido, responsable ausente, updater ausente, Team ID distinto y release marcada
como pre-release en el feed. Sin red ni instalaciones.
"""

from __future__ import annotations

import json
import os
import shutil
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import motores, rutas, util  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores


def entrada(**origen) -> dict:
    base = {"tipo": "github-release", "repo": "Org/Prueba", "asset": r"^prueba-[0-9.]+-arm64\.tar\.gz$"}
    base.update(origen)
    return {"nombre": "Prueba", "gestion": "registro", "origen": base}


def auditoria(**extras) -> dict:
    """Auditoría tipada válida de un actualizador; `extras` la muta para los negativos."""
    base = {
        "estado": "verificado",
        "fuente": {"tipo": "github_release", "ref": "Org/Repo"},
        "version": "ultima_estable",
        "verificacion": {"tipo": "digest_asset_publicado"},
        "rollback": {"mecanismo": "enlace anterior conservado", "probado": True},
        "responsable": "mantenimiento",
    }
    base.update(extras)
    return base


def entrada_actualizador(mant) -> dict:
    """Entrada de gestión «actualizador» cuyo updater declarado existe en el árbol."""
    return {
        "nombre": "Act",
        "gestion": "actualizador",
        "actualizador": "runtimes-locales",
        "origen": {"tipo": "github-release", "repo": "Org/Repo"},
        "mantenimiento": mant,
    }


class TestCanales(unittest.TestCase):
    def test_migra_entradas_anteriores_a_a37_u6(self):
        self.assertEqual(motores.canal({"tipo": "github-release", "version_fijada": "1.2.3"}), motores.CANAL_VERIFICADA)
        self.assertEqual(motores.canal({"tipo": "github-tag", "version_fijada": "1.2.3"}), motores.CANAL_VERIFICADA)
        self.assertEqual(motores.canal({"tipo": "pypi", "version_fijada": "1.2.3"}), motores.CANAL_FIJADA)
        self.assertEqual(
            motores.canal({"congelada": {"motivo": "motivo técnico suficientemente largo"}}), motores.CANAL_CONGELADA
        )
        self.assertEqual(motores.canal({}), motores.CANAL_ESTABLE)
        self.assertEqual(motores.canal({"canal": "fijada", "version_fijada": "1.2.3"}), motores.CANAL_FIJADA)

    def test_canal_desconocido_falla_cerrado(self):
        with self.assertRaises(motores.SinMotor):
            motores.canal({"canal": "beta"})

    def test_ultima_verificada_migra_la_semilla_y_exige_estable_en_el_canal(self):
        self.assertEqual(motores.ultima_verificada_de({"version_fijada": "0.8.4"}), "0.8.4")
        self.assertEqual(
            motores.ultima_verificada_de({"canal": motores.CANAL_VERIFICADA, "ultima_verificada": "0.8.4"}), "0.8.4"
        )
        with self.assertRaises(motores.SinMotor):
            motores.ultima_verificada_de({"canal": motores.CANAL_VERIFICADA, "ultima_verificada": "1.2.3rc1"})

    def test_pins_solo_estables_y_sin_pre_release(self):
        # Una RC fijada es error de esquema; un pin de build exacto (prism) sigue valiendo.
        self.assertEqual(motores.version_fijada_de({"canal": motores.CANAL_FIJADA, "version_fijada": "1.2.3"}), "1.2.3")
        self.assertEqual(
            motores.version_fijada_de({"canal": motores.CANAL_CONGELADA, "version_fijada": "prism-b12178-03ec600"}),
            "prism-b12178-03ec600",
        )
        with self.assertRaises(motores.SinMotor):
            motores.version_fijada_de({"canal": motores.CANAL_FIJADA, "version_fijada": "1.2.3rc1"})
        with self.assertRaises(motores.SinMotor):
            motores.version_fijada_de({"canal": motores.CANAL_CONGELADA, "version_fijada": "1.2.3rc1"})
        with self.assertRaises(motores.SinMotor):
            motores.ultima_verificada_de({"canal": motores.CANAL_FIJADA, "ultima_verificada": "1.2.3rc1"})


class TestRegistroReal(unittest.TestCase):
    def test_todos_los_registro_validan_su_esquema(self):
        for ident, m in motores.registro().items():
            if isinstance(m, dict) and m.get("gestion") == "registro":
                with self.subTest(ident):
                    r = motores.esquema(ident)
                    self.assertIn(r["canal"], motores.CANALES)
                    if r["canal"] == motores.CANAL_CONGELADA:
                        self.assertTrue(r["congelada"]["motivo"])
                        self.assertTrue(r["congelada"]["desde"])
                        self.assertTrue(r["congelada"]["condicion"])
                    if r["canal"] == motores.CANAL_FIJADA:
                        self.assertIsNotNone(r["version_fijada"] or (m.get("origen") or {}).get("commit"))

    def test_omlx_sushi_y_prism_quedan_como_el_canal_manda(self):
        omlx = motores.esquema("omlx")
        self.assertEqual(
            (omlx["canal"], omlx["ultima_verificada"], omlx["version_fijada"]),
            (motores.CANAL_VERIFICADA, "0.8.4", None),
        )
        self.assertEqual(motores.esquema("sushi")["canal"], motores.CANAL_VERIFICADA)
        self.assertEqual(motores.esquema("rapid-mlx")["canal"], motores.CANAL_VERIFICADA)
        prism = motores.esquema("llamacpp-prism")
        self.assertEqual(prism["canal"], motores.CANAL_CONGELADA)
        self.assertEqual(prism["congelada"]["responsable"], "mantenimiento de motores")
        self.assertIn("LoRA", prism["congelada"]["condicion"])

    def test_version_verificada_respeta_pin_congelacion_y_estado(self):
        self.assertEqual(motores.version_verificada("rapid-mlx"), "1.1.5")
        self.assertEqual(motores.version_verificada("llamacpp-prism"), "prism-b12178-03ec600")
        self.assertEqual(motores.version_verificada("omlx"), "0.8.4")
        util.guardar_json(motores.INSTALADOS, {"omlx": {"verificada": "0.7.0"}})
        self.assertEqual(motores.version_verificada("omlx"), "0.8.4")  # por debajo de la semilla no manda
        util.guardar_json(motores.INSTALADOS, {"omlx": {"verificada": "0.9.0"}})
        self.assertEqual(motores.version_verificada("omlx"), "0.9.0")


class TestCongelacionYDescarte(unittest.TestCase):
    def test_congelacion_estructurada_y_compatible(self):
        c = motores.congelacion(
            {
                "congelada": {
                    "motivo": "x" * 30,
                    "desde": "2026-12-04",
                    "condicion": "humo con el modelo real",
                    "responsable": "mantenimiento",
                }
            }
        )
        self.assertEqual((c["desde"], c["responsable"]), ("2026-12-04", "mantenimiento"))
        self.assertEqual(motores.congelada({"congelada": {"motivo": "x" * 30}}), "x" * 30)

    def test_congelacion_invalida_falla_cerrada(self):
        for valor in (
            True,
            {},
            {"motivo": "corto"},
            {"motivo": "x" * 30, "desde": "04-12-2026"},
            {"motivo": "x" * 30, "condicion": "corta"},
            {"motivo": "x" * 30, "responsable": ""},
            {"motivo": "x" * 30, "desde": "2026-99-99"},
            {"motivo": "x" * 30, "desde": "2026-02-30"},
        ):
            with self.subTest(valor=valor), self.assertRaises(motores.SinMotor):
                motores.congelacion({"congelada": valor})

    def test_rvc_tiene_descarte_estructurado(self):
        d = motores.esquema("rvc")["descarte"]
        self.assertEqual(d["desde"], "2026-11-25")
        self.assertGreaterEqual(len(d["motivo"]), motores.MOTIVO_MINIMO)
        self.assertEqual(d["responsable"], "mantenimiento de motores")

    def test_descarte_antiguo_migra_con_su_nota_y_sin_motivo_falla(self):
        self.assertIn(
            "fairseq", motores.descarte({"descartado": True, "nota": "fairseq solo publica sdist " * 3})["motivo"]
        )
        with self.assertRaises(motores.SinMotor):
            motores.descarte({"descartado": True, "nota": "corto"})

    def test_descarte_con_fecha_imposible_falla(self):
        for desde in ("2026-99-99", "2026-02-30"):
            with self.subTest(desde), self.assertRaises(motores.SinMotor):
                motores.descarte({"descartado": {"motivo": "x" * 30, "desde": desde}})


class TestActualizadores(unittest.TestCase):
    def test_los_actualizadores_declaran_la_auditoria_tipada(self):
        actualizadores = {
            i for i, m in motores.registro().items() if isinstance(m, dict) and m.get("gestion") == "actualizador"
        }
        # MTPLX 3 se instala por versión desde el registro (`gestion: registro`): ya no tiene actualizador propio.
        self.assertEqual(actualizadores, {"mlx-serve", "llamacpp", "qwegn", "strata", "splash",
                                          "megakernel", "nanoattention"})
        for ident in actualizadores:
            with self.subTest(ident):
                d = motores.esquema(ident)["mantenimiento"]
                self.assertIn(d["estado"], motores.ESTADOS_MANTENIMIENTO)
                for campo in motores.CAMPOS_MANTENIMIENTO:
                    self.assertIn(campo, d)
                self.assertIn(d["garantias"], ("suficientes", "insuficientes"))
                if d["garantias"] == "insuficientes":
                    self.assertTrue(d["motivo"].strip())
                self.assertIsNone(motores.motivo_sin_automatico(ident))

    def test_la_auditoria_tipada_rechaza_las_mutaciones(self):
        casos = {
            "fuente con tipo desconocido": auditoria(fuente={"tipo": "correo", "ref": "Org/Repo"}),
            "fuente sin ref": auditoria(fuente={"tipo": "github_release", "ref": ""}),
            "fuente ref que no es repo ni URL": auditoria(fuente={"tipo": "github_release", "ref": "cualquiera"}),
            "version que no es exacta ni ultima_estable": auditoria(version="sha256"),
            "sha256_fijo sin valor": auditoria(verificacion={"tipo": "sha256_fijo"}),
            "sha256_fijo con valor inválido": auditoria(verificacion={"tipo": "sha256_fijo", "valor": "zz"}),
            "firma_ed25519 sin clave ni referencia": auditoria(verificacion={"tipo": "firma_ed25519"}),
            "commit_exacto sin decir de dónde sale": auditoria(verificacion={"tipo": "commit_exacto"}),
            "rollback sin mecanismo": auditoria(rollback={"probado": True}),
            "rollback probado que no es bool": auditoria(rollback={"mecanismo": "enlace", "probado": "sí"}),
            "responsable ausente": {k: v for k, v in auditoria().items() if k != "responsable"},
            "responsable nulo": auditoria(responsable=None),
            "motivo con garantías suficientes": auditoria(motivo="no cabe"),
            "insuficientes sin motivo": auditoria(verificacion=None, rollback=None),
        }
        for nombre, mant in casos.items():
            with self.subTest(nombre), self.assertRaises(motores.SinMotor):
                motores.mantenimiento("act", {"act": entrada_actualizador(mant)})

    def test_sha256_fijo_y_firma_del_feed_vale(self):
        d = motores.mantenimiento(
            "act", {"act": entrada_actualizador(auditoria(verificacion={"tipo": "sha256_fijo", "valor": "a" * 64}))}
        )
        self.assertEqual(d["garantias"], "suficientes")
        d = motores.mantenimiento(
            "act",
            {"act": entrada_actualizador(auditoria(verificacion={"tipo": "firma_ed25519", "referencia": "feed"}))},
        )
        self.assertEqual(d["garantias"], "suficientes")
        d = motores.mantenimiento(
            "act",
            {"act": entrada_actualizador(auditoria(verificacion={"tipo": "commit_exacto", "referencia": "fijado en Brida"}))},
        )
        self.assertEqual(d["garantias"], "suficientes")

    def test_insuficientes_exigen_motivo_y_no_se_activan(self):
        mant = auditoria(verificacion=None, rollback=None, motivo="sin verificación ni vuelta atrás de Brida")
        d = motores.mantenimiento("act", {"act": entrada_actualizador(mant)})
        self.assertEqual(d["garantias"], "insuficientes")
        self.assertIn("sin verificación", d["motivo"])
        self.assertEqual(motores.motivo_sin_automatico("act", {"act": entrada_actualizador(mant)}), d["motivo"])

    def test_un_updater_ausente_no_se_activa(self):
        roto = dict(entrada_actualizador(auditoria()), actualizador="no-existe-en-el-sistema")
        with self.assertRaises(motores.SinMotor):
            motores.mantenimiento("inventado", {"inventado": roto})
        self.assertTrue(motores.motivo_sin_automatico("inventado", {"inventado": roto}))


class TestNegativosDelEsquema(unittest.TestCase):
    def test_catalogo_con_pin_incompleto_o_incoherente(self):
        casos = {
            "canal desconocido": entrada(canal="beta"),
            "fijada sin versión": entrada(canal=motores.CANAL_FIJADA),
            "fijada con congelación": entrada(
                canal=motores.CANAL_FIJADA, version_fijada="1.2.3", congelada={"motivo": "x" * 30}
            ),
            "verificada sin semilla": entrada(canal=motores.CANAL_VERIFICADA),
            "verificada con pre-release": entrada(canal=motores.CANAL_VERIFICADA, ultima_verificada="1.2.3rc1"),
            "congelada sin motivo": entrada(canal=motores.CANAL_CONGELADA, version_fijada="1.2.3"),
            "congelada sin versión": entrada(canal=motores.CANAL_CONGELADA, congelada={"motivo": "x" * 30}),
            "estable con pin": entrada(canal=motores.CANAL_ESTABLE, version_fijada="1.2.3"),
            "fijada con RC": entrada(canal=motores.CANAL_FIJADA, version_fijada="1.2.3rc1"),
        }
        for nombre, e in casos.items():
            with self.subTest(nombre), self.assertRaises(motores.SinMotor):
                motores.esquema("prueba", {"prueba": e})

    def test_un_commit_de_40_hexadecimales_vale_como_pin(self):
        e = entrada(tipo="github-commit", commit="a" * 40, canal=motores.CANAL_FIJADA,
                    fijacion={"motivo": "El proyecto no publica versiones estables."})
        self.assertEqual(motores.esquema("prueba", {"prueba": e})["canal"], motores.CANAL_FIJADA)
        e["origen"]["commit"] = "rama"
        with self.assertRaises(motores.SinMotor):
            motores.esquema("prueba", {"prueba": e})


class TestNegativosDeCanal(unittest.TestCase):
    def test_release_sin_digest_no_se_activa(self):
        e = entrada(canal=motores.CANAL_FIJADA, version_fijada="1.2.3")
        rel = {"tag_name": "v1.2.3", "draft": False, "assets": [
            {"name": "prueba-1.2.3-arm64.tar.gz", "size": 1,
             "browser_download_url": "https://github.com/Org/Prueba/releases/download/v1.2.3/x.tar.gz"}]}
        with parches_motores.parchear(motores, "registro", lambda: {"prueba": e}), \
                parches_motores.parchear(motores, "_get_json", lambda url: rel):
            with self.assertRaises(motores.SinMotor):
                motores.ultima_version("prueba")

    def test_una_release_anterior_no_baja_la_verificada(self):
        e = entrada(canal=motores.CANAL_VERIFICADA, ultima_verificada="2.0.0")
        anterior = {"tag_name": "v1.9.0", "draft": False, "prerelease": False, "assets": [
            {"name": "prueba-1.9.0-arm64.tar.gz", "digest": "sha256:" + "a" * 64, "size": 1,
             "browser_download_url": "https://github.com/Org/Prueba/releases/download/v1.9.0/x.tar.gz"}]}
        exacta = {"tag_name": "v2.0.0", "draft": False, "prerelease": False, "assets": [
            {"name": "prueba-2.0.0-arm64.tar.gz", "digest": "sha256:" + "b" * 64, "size": 1,
             "browser_download_url": "https://github.com/Org/Prueba/releases/download/v2.0.0/x.tar.gz"}]}

        def api(url):
            return [anterior] if "/releases?per_page=" in url else exacta

        with parches_motores.parchear(motores, "registro", lambda: {"prueba": e}), parches_motores.parchear(motores, "_get_json", api):
            info = motores.ultima_version("prueba")
        self.assertEqual((info["version"], info["canal"]), ("2.0.0", motores.CANAL_VERIFICADA))

    def test_una_release_marcada_como_prerelease_no_se_activa(self):
        # El canal fijado pide su release exacta; si el feed la marca como pre-release, no se activa.
        e = entrada(canal=motores.CANAL_FIJADA, version_fijada="1.2.3")
        rel = {"tag_name": "v1.2.3", "draft": False, "prerelease": True, "assets": [
            {"name": "prueba-1.2.3-arm64.tar.gz", "digest": "sha256:" + "a" * 64, "size": 1,
             "browser_download_url": "https://github.com/Org/Prueba/releases/download/v1.2.3/x.tar.gz"}]}
        with parches_motores.parchear(motores, "registro", lambda: {"prueba": e}), \
                parches_motores.parchear(motores, "_get_json", lambda url: rel):
            with self.assertRaises(motores.SinMotor):
                motores.ultima_version("prueba")


class TestFirmaDeBinarios(unittest.TestCase):
    """Negativo: Team ID distinto en la comprobación de firma de binarios (el mecanismo vivo está en
    humo_motores.verificar_cli_ollama). Sin codesign real: se simulan sus salidas."""

    def _casa(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        base = tempfile.mkdtemp(prefix="a37-u6-r2-firma-", dir=rutas.NVME_PRUEBAS)
        raiz = os.path.join(base, "0.1.0")
        os.makedirs(raiz)
        binario = os.path.join(raiz, "ollama")
        with open(binario, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\n")
        os.chmod(binario, 0o755)
        self.addCleanup(shutil.rmtree, base, True)
        return binario, raiz

    def test_team_id_distinto_falla(self):
        from gestor_modelos import humo_motores

        def falso(argv, **kw):
            if argv[0].endswith("codesign") and "-dv" in argv:
                return SimpleNamespace(returncode=0, stdout="",
                                       stderr="TeamIdentifier=OTROEQUIPO\nAuthority=Developer ID Application: Otro (OTROEQUIPO)")
            if argv[0].endswith("spctl"):
                return SimpleNamespace(returncode=0, stdout="", stderr="accepted")
            return SimpleNamespace(returncode=0, stdout="client version is 0.1.0\n", stderr="")

        binario, raiz = self._casa()
        with mock.patch.object(humo_motores.subprocess, "run", side_effect=falso):
            estado, detalle = humo_motores.verificar_cli_ollama(binario, raiz)
        self.assertEqual(estado, "fallo")
        self.assertIn("Developer ID oficial", detalle)

    def test_team_id_oficial_y_notarizacion_verifican(self):
        from gestor_modelos import humo_motores
        equipo = humo_motores.OLLAMA_EQUIPO

        def falso(argv, **kw):
            if argv[0].endswith("codesign"):
                if "-dv" in argv:
                    return SimpleNamespace(returncode=0, stdout="",
                                           stderr=f"TeamIdentifier={equipo}\nAuthority=Developer ID Application: Ollama ({equipo})")
                return SimpleNamespace(returncode=0, stdout="", stderr="")
            if argv[0].endswith("spctl"):
                return SimpleNamespace(returncode=0, stdout="", stderr="Notarized Developer ID")
            return SimpleNamespace(returncode=0, stdout="client version is 0.1.0\n", stderr="")

        binario, raiz = self._casa()
        with mock.patch.object(humo_motores.subprocess, "run", side_effect=falso):
            estado, detalle = humo_motores.verificar_cli_ollama(binario, raiz)
        self.assertEqual(estado, "ok", detalle)
        self.assertIn(equipo, detalle)


class TestAutopilotoSinGarantias(unittest.TestCase):
    """El autopiloto no actualiza solo un actualizador con garantías insuficientes."""

    def setUp(self):
        catalogo = json.loads(json.dumps(motores.registro()))
        catalogo["strata"]["mantenimiento"].update(verificacion=None, motivo="su verificación no tiene tipo")
        parche = parches_motores.parchear(motores, "registro", lambda: catalogo)
        parche.start()
        self.addCleanup(parche.stop)

    def test_el_autopiloto_no_actualiza_un_actualizador_insuficiente(self):
        from gestor_modelos import actualizaciones_elemento as ae

        llamadas = []
        col = {"motores": motores, "instalar_motor": lambda ident, info, probar: llamadas.append(ident)}
        res = ae._aplicar_auto({"id": "motor:strata", "categoria": "motor"},
                               {"canales": {}, "comprobado": {}}, col, time.time())
        self.assertEqual(res["estado"], "fallido")
        self.assertIn(motores.motivo_sin_automatico("strata"), res["motivo"])
        self.assertEqual(llamadas, [])

    def test_permitencia_por_motor_del_autopiloto(self):
        self.assertTrue(motores.motivo_sin_automatico("strata"))
        self.assertIsNone(motores.motivo_sin_automatico("mlx-serve"))
        self.assertIsNone(motores.motivo_sin_automatico("mtplx"))  # registro: se instala por versión
        self.assertIsNone(motores.motivo_sin_automatico("omlx"))  # registro: lo actualiza el autopiloto


if __name__ == "__main__":
    unittest.main()
