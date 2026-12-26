"""Los motores con `version_fijada` siguen el canal «última estable verificada»; solo los que declaran `origen.congelada`
con motivo se quedan quietos.

Comportamiento, no números de versión: las versiones de los dobles son inventadas (1.2.x) y la entrada de oMLX se copia
del registro real. Nada de red (la API de GitHub es un doble), nada de procesos reales ni de instalaciones: el entorno
de la rueda y el humo son dobles. Todo bajo el sandbox de pruebas (GESTOR_PRUEBA).
"""
from __future__ import annotations

import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shlex
import shutil
import tempfile
import time
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

from gestor_modelos import actualizaciones_elemento as ae
from gestor_modelos import humo_motores, motores, motores_prueba, motores_reconciliar, reversibles, rutas, util
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import _parches_motores as parches_motores

REAL = json.loads(json.dumps(motores.registro()))
EN_USO_REAL = motores._versiones_en_uso   # el de verdad; las pruebas de instalación lo sustituyen por un doble
BIN = Path(entorno.binarios(str(Path(__file__).resolve().parents[2])))
SEMILLA, NUEVA = "1.2.3", "1.2.4"


def rueda(version: str) -> str:
    return f"omlx-{version}-cp312-cp312-macosx_15_0_universal2.whl"


def sha(version: str) -> str:
    return hashlib.sha256(version.encode()).hexdigest()


def release(tag: str, *, prerelease: bool = False, draft: bool = False, assets: bool = True) -> dict:
    version = tag[1:] if tag.startswith("v") else tag
    pieza = [{"name": rueda(version), "digest": f"sha256:{sha(version)}", "size": 1000,
              "browser_download_url": f"https://github.com/jundot/omlx/releases/download/{tag}/{rueda(version)}"},
             {"name": rueda(version).replace("cp312", "cp311"), "digest": f"sha256:{'e' * 64}", "size": 1,
              "browser_download_url": "https://github.com/jundot/omlx/releases/download/x/otra.whl"}]
    return {"tag_name": tag, "draft": draft, "prerelease": prerelease, "published_at": "2026-12-04T02:23:23Z",
            "assets": pieza if assets else [], "body": ""}


class Api:
    """Doble de la API de GitHub: el listado y las etiquetas exactas; apunta cada URL consultada."""

    def __init__(self, lista, exactas=None):
        self.lista, self.exactas, self.vistos = lista, exactas or {}, []

    def __call__(self, url):
        self.vistos.append(url)
        if "/releases?per_page=" in url:
            return self.lista
        etiqueta = url.rsplit("/releases/tags/", 1)[1]
        if etiqueta in self.exactas:
            return self.exactas[etiqueta]
        for rel in self.lista:
            if rel["tag_name"] == etiqueta:
                return rel
        raise urllib.error.HTTPError(url, 404, "no existe", {}, None)


def entrada(version: str = SEMILLA, **origen) -> dict:
    """Copia la entrada real de oMLX con la semilla del caso. `ultima_verificada` y `version_fijada` van
    separadas: aquí se parte del esquema antiguo (semilla en `version_fijada`) para probar la migración."""
    e = json.loads(json.dumps(REAL["omlx"]))
    e["origen"].pop("canal", None)
    e["origen"].pop("ultima_verificada", None)
    e["origen"]["version_fijada"] = version
    e["origen"].update(origen)
    return e


class Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="canal01-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        for ruta in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS, motores_prueba.ESTADO):
            with contextlib.suppress(OSError):
                os.unlink(ruta)
        self.base = os.path.join(self.dir, "omlx-registro")
        os.makedirs(self.base)
        self.entrada = entrada()
        self.patch(motores, "registro", lambda: {"omlx": self.entrada})
        self.patch(motores, "carpeta", lambda ident: self.base)
        self.patch(motores, "en_nvme", lambda ident: False)

    def patch(self, objeto, nombre, valor):
        p = parches_motores.parchear(objeto, nombre, valor)
        p.start()
        self.addCleanup(p.stop)

    def info(self, version):
        return {"version": version, "asset": rueda(version), "sha256": sha(version), "tam": 1,
                "url": f"https://github.com/jundot/omlx/releases/download/v{version}/{rueda(version)}"}

    def doblar_instalacion(self):
        """Sin red ni entornos reales: si una instalación llegara a ejecutarse, solo crearía el binario de juguete."""
        self.patch(motores, "_ayuda", lambda *a, **k: None)
        self.patch(motores, "_versiones_en_uso", lambda base: set())

        def entorno(m, info, etapa, al_progreso=None):
            destino = os.path.join(etapa, m["binario"])
            os.makedirs(os.path.dirname(destino), exist_ok=True)
            with open(destino, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 0\n")
            os.chmod(destino, 0o755)
            return {}

        self.patch(motores, "_instalar_entorno", entorno)

    def malos(self):
        return sorted(motores.versiones_malas("omlx"))

    def instalada(self):
        return (util.leer_json(motores.INSTALADOS, {}) or {}).get("omlx", {})

    def sembrar(self, *versiones, activa=None, anterior=None, **estado):
        """Carpetas de versión ya instaladas por este registro y el estado que las anota."""
        for v in versiones:
            os.makedirs(os.path.join(self.base, v, ".venv", "bin"), exist_ok=True)
            with open(os.path.join(self.base, v, ".venv", "bin", "omlx"), "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 0\n")
            os.chmod(os.path.join(self.base, v, ".venv", "bin", "omlx"), 0o755)
        for nombre, destino in (("actual", activa), ("anterior", anterior)):
            if destino:
                if os.path.lexists(os.path.join(self.base, nombre)):
                    os.unlink(os.path.join(self.base, nombre))
                os.symlink(destino, os.path.join(self.base, nombre))
        util.guardar_json(motores.INSTALADOS, {"omlx": {"version": activa or versiones[-1], "versiones": list(versiones),
                                                         **estado}})


class TestCanal(Base):
    def test_ofrece_la_estable_mas_nueva_con_su_digest(self):
        api = Api([release(f"v{NUEVA}"), release(f"v{SEMILLA}")])
        with parches_motores.parchear(motores, "_get_json", api):
            info = motores.ultima_version("omlx")
        self.assertEqual((info["version"], info["canal"], info["verificada"]), (NUEVA, motores.CANAL_VERIFICADA, SEMILLA))
        self.assertEqual((info["sha256"], info["asset"]), (sha(NUEVA), rueda(NUEVA)))
        self.assertEqual(len(api.vistos), 1)

    def test_la_version_se_devuelve_sin_v_igual_que_la_carpeta_instalada(self):
        """Con «v» la pasada vería `v1.2.3 != 1.2.3` y reinstalaría la misma versión cada hora."""
        with parches_motores.parchear(motores, "_get_json", Api([release(f"v{SEMILLA}")])):
            self.assertEqual(motores.ultima_version("omlx")["version"], SEMILLA)

    def test_rc_y_dev_no_entran_aunque_github_no_las_marque_como_prerelease(self):
        api = Api([release("v1.2.5rc2"), release("v1.2.5.dev1"), release("v1.2.5rc1", assets=False),
                   release(f"v{NUEVA}"), release(f"v{SEMILLA}")])
        with parches_motores.parchear(motores, "_get_json", api):
            self.assertEqual(motores.ultima_version("omlx")["version"], NUEVA)
        solo_previas = Api([release("v1.2.5rc2"), release("v1.2.5.dev1")], {f"v{SEMILLA}": release(f"v{SEMILLA}")})
        with parches_motores.parchear(motores, "_get_json", solo_previas):
            info = motores.ultima_version("omlx")
        self.assertEqual(info["version"], SEMILLA)   # nada estable mejor: se queda la verificada
        self.assertTrue(solo_previas.vistos[-1].endswith(f"/releases/tags/v{SEMILLA}"))

    def test_las_previas_solo_si_el_usuario_elige_beta_en_su_ficha(self):
        """oMLX sigue la última estable verificada; una RC solo llega tras elegir Beta, y queda registrado."""
        # (el patrón de asset real de oMLX solo admite ruedas de versión numérica: aquí se abre para probar el canal)
        self.entrada = entrada(asset=r"^omlx-[0-9][0-9A-Za-z.]*-cp312-cp312-macosx_15_0_universal2\.whl$")
        api = Api([release("v1.2.5rc2"), release(f"v{SEMILLA}")])
        with parches_motores.parchear(motores, "_get_json", api):
            with contextlib.suppress(OSError):
                os.unlink(ae._ruta_registro())
            por_defecto = ae._politica_de(ae._leer(), "motor:omlx", "motor")["canal"]
            self.assertEqual((por_defecto, ae._fuente_motor("omlx", por_defecto)["version"]), ("estable", SEMILLA))
            self.assertEqual(ae.canal({"elemento": "motor:omlx", "canal": "beta"})["estado"], "completado")
            elegida = ae._politica_de(ae._leer(), "motor:omlx", "motor")
            self.assertEqual(elegida["canal"], "beta")
            self.assertTrue(elegida["actualizado"])
            self.assertEqual(ae._fuente_motor("omlx", elegida["canal"])["version"], "1.2.5rc2")
            self.assertEqual(motores.ultima_version("omlx")["version"], SEMILLA)   # la pasada horaria no lo hereda

    def test_nunca_baja_de_la_ultima_verificada(self):
        """Si la verificada fue retirada del listado, se pide su etiqueta exacta: no se ofrece una anterior."""
        util.guardar_json(motores.INSTALADOS, {"omlx": {"version": NUEVA, "verificada": NUEVA}})
        api = Api([release(f"v{SEMILLA}")], {f"v{NUEVA}": release(f"v{NUEVA}")})
        with parches_motores.parchear(motores, "_get_json", api):
            info = motores.ultima_version("omlx")
        self.assertEqual((info["version"], info["verificada"]), (NUEVA, NUEVA))

    def test_una_verificada_por_debajo_de_la_semilla_no_manda(self):
        util.guardar_json(motores.INSTALADOS, {"omlx": {"verificada": "1.0.0"}})
        self.assertEqual(motores.version_verificada("omlx"), SEMILLA)

    def test_una_version_mala_se_salta_con_o_sin_v(self):
        for anotada in (NUEVA, f"v{NUEVA}"):
            util.guardar_json(motores.MALOS, {"omlx": [anotada]})
            with parches_motores.parchear(motores, "_get_json", Api([release(f"v{NUEVA}"), release(f"v{SEMILLA}")])):
                self.assertEqual(motores.ultima_version("omlx")["version"], SEMILLA, anotada)

    def test_una_fijada_no_estable_sin_congelar_no_se_ofrece(self):
        self.entrada = entrada("1.2.5.dev1")
        with parches_motores.parchear(motores, "_get_json", lambda url: self.fail("no debe consultar la red")):
            with self.assertRaises(motores.SinMotor):
                motores.ultima_version("omlx")


class TestCongelada(Base):
    MOTIVO = "el único consumidor está calibrado contra este build exacto"

    def setUp(self):
        super().setUp()
        self.doblar_instalacion()

    def test_congelada_pide_solo_su_etiqueta_y_lo_dice(self):
        self.entrada = entrada(congelada={"motivo": self.MOTIVO})
        api = Api([release(f"v{NUEVA}")], {f"v{SEMILLA}": release(f"v{SEMILLA}")})
        with parches_motores.parchear(motores, "_get_json", api):
            info = motores.ultima_version("omlx")
        self.assertEqual(api.vistos, [f"https://api.github.com/repos/jundot/omlx/releases/tags/v{SEMILLA}"])
        self.assertEqual((info["version"], info["canal"], info["motivo"]), (SEMILLA, motores.CANAL_CONGELADA, self.MOTIVO))

    def test_una_etiqueta_literal_que_no_es_semver_solo_vale_congelada(self):
        """llama.cpp de PrismML: `prism-b12178-03ec600` no es una versión estable, pero es un pin deliberado."""
        etiqueta = "prism-b1-abc1234"
        origen = {"tipo": "github-release", "repo": "Org/fork", "asset": r"^llama-prism-b1-abc1234-bin-macos-arm64\.tar\.gz$",
                  "verificacion": "digest", "version_fijada": etiqueta}
        rel = {"tag_name": etiqueta, "draft": False, "prerelease": False, "assets": [
            {"name": "llama-prism-b1-abc1234-bin-macos-arm64.tar.gz", "digest": f"sha256:{'a' * 64}", "size": 5,
             "browser_download_url": f"https://github.com/Org/fork/releases/download/{etiqueta}/x.tar.gz"}]}
        congelado = {"nombre": "Fork", "gestion": "registro", "origen": {**origen, "congelada": {"motivo": self.MOTIVO}}}
        libre = {"nombre": "Fork", "gestion": "registro", "origen": origen}
        api = Api([], {etiqueta: rel})
        with parches_motores.parchear(motores, "registro", lambda: {"fork": congelado}), parches_motores.parchear(motores, "_get_json", api):
            info = motores.ultima_version("fork")
        self.assertEqual((info["version"], info["canal"]), (etiqueta, motores.CANAL_CONGELADA))
        self.assertEqual(api.vistos, [f"https://api.github.com/repos/Org/fork/releases/tags/{etiqueta}"])   # sin «v»
        with parches_motores.parchear(motores, "registro", lambda: {"fork": libre}), \
                parches_motores.parchear(motores, "_get_json", lambda url: self.fail("sin red")):
            with self.assertRaises(motores.SinMotor):
                motores.ultima_version("fork")

    def instantanea(self):
        """Todo lo que una instalación podría mover: carpetas, enlaces y estado."""
        enlaces = {n: os.readlink(os.path.join(self.base, n)) for n in sorted(os.listdir(self.base))
                   if os.path.islink(os.path.join(self.base, n))}
        return sorted(os.listdir(self.base)), enlaces, self.instalada(), self.malos()

    def test_instalar_con_version_explicita_no_salta_la_congelacion(self):
        """Una versión pedida a mano no cambia «actual» de un motor congelado, ni deja carpetas ni estado."""
        self.entrada = entrada(congelada={"motivo": self.MOTIVO})
        self.sembrar(SEMILLA, activa=SEMILLA)
        antes = self.instantanea()
        llamadas = []
        with self.assertRaises(motores.SinMotor) as c:
            motores.instalar("omlx", lambda b: llamadas.append(b) or ("ok", "humo"), self.info(NUEVA), marcar_mala=True)
        self.assertIn("congelado", str(c.exception))
        self.assertIn(self.MOTIVO, str(c.exception))
        self.assertEqual(llamadas, [])
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), SEMILLA)
        self.assertEqual(self.instantanea(), antes)

    def test_la_congelacion_tambien_se_aplica_con_la_etiqueta_con_v(self):
        self.entrada = entrada(congelada={"motivo": self.MOTIVO})
        self.sembrar(SEMILLA, activa=SEMILLA)
        info = {**self.info(NUEVA), "version": f"v{NUEVA}"}
        with self.assertRaises(motores.SinMotor):
            motores.instalar("omlx", lambda b: ("ok", "humo"), info)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), SEMILLA)
        self.assertEqual(motores.congelada(self.entrada["origen"]), self.MOTIVO)

    def test_congelada_sin_pedir_version_instala_solo_la_fijada(self):
        """Sin versión explícita, la propia resolución ofrece la fijada y esa sí se instala."""
        self.entrada = entrada(congelada={"motivo": self.MOTIVO})
        api = Api([release(f"v{NUEVA}")], {f"v{SEMILLA}": release(f"v{SEMILLA}")})
        self.patch(motores, "_get_json", api)
        self.patch(motores, "_instalar_en_etapa", lambda ident, m, info, *a: {"version": info["version"]})
        self.assertEqual(motores.instalar("omlx", lambda b: ("ok", "humo"))["version"], SEMILLA)

    def test_instalar_en_congelada_invalida_no_cambia_nada(self):
        self.sembrar(SEMILLA, activa=SEMILLA)
        for valor in (True, {}, {"motivo": "corto"}):
            self.entrada = entrada(congelada=valor)
            antes = self.instantanea()
            for pedida in (NUEVA, SEMILLA):
                with self.assertRaises(motores.SinMotor, msg=repr((valor, pedida))):
                    motores.instalar("omlx", lambda b: ("ok", "humo"), self.info(pedida))
            self.assertEqual(self.instantanea(), antes)

    def test_una_congelada_sin_motivo_documentado_falla_cerrada(self):
        for valor in (True, {}, {"motivo": ""}, {"motivo": "porque sí"}, "motivo"):
            self.entrada = entrada(congelada=valor)
            with parches_motores.parchear(motores, "_get_json", lambda url: self.fail("no debe consultar la red")):
                with self.assertRaises(motores.SinMotor, msg=repr(valor)):
                    motores.ultima_version("omlx")
        self.assertIsNone(motores.congelada({"congelada": False}))
        self.assertIsNone(motores.congelada({}))

    def test_en_el_registro_real_cada_canal_declara_su_pin_o_su_congelacion(self):
        registro = {i: e for i, e in REAL.items() if isinstance(e, dict) and e.get("gestion") == "registro"}
        self.assertEqual(motores.esquema("omlx", REAL)["canal"], motores.CANAL_VERIFICADA)
        self.assertEqual(motores.esquema("omlx", REAL)["ultima_verificada"], REAL["omlx"]["origen"]["ultima_verificada"])
        self.assertEqual(motores.esquema("rapid-mlx", REAL)["canal"], motores.CANAL_VERIFICADA)
        self.assertEqual(motores.esquema("rapid-mlx", REAL)["ultima_verificada"], "1.1.5")
        self.assertEqual(motores.esquema("llamacpp-prism", REAL)["canal"], motores.CANAL_CONGELADA)
        self.assertTrue(motores.esquema("llamacpp-prism", REAL)["congelada"]["condicion"])
        for ident, entrada in registro.items():
            if (entrada.get("origen") or {}).get("version_fijada") is not None:
                motivo = motores.congelada(entrada["origen"])   # lanza si está mal declarada
                if "congelada" in entrada["origen"]:
                    self.assertGreaterEqual(len(motivo), motores.MOTIVO_MINIMO)
        self.assertIsNone(motores.congelada(REAL["omlx"]["origen"]), "oMLX no tiene razón técnica para quedarse quieto")
        self.assertTrue(motores.congelada(REAL["llamacpp-prism"]["origen"]))


class TestInstalacion(Base):
    """Instalar por etapas con dobles del entorno y del humo: avanza la verificada solo si el humo pasa."""

    def setUp(self):
        super().setUp()
        self.sembrar(SEMILLA, activa=SEMILLA)
        self.doblar_instalacion()

    def test_si_el_humo_pasa_avanza_la_verificada_y_se_conserva_la_anterior(self):
        r = motores.instalar("omlx", lambda b: ("ok", "humo doble"), self.info(NUEVA), marcar_mala=True)
        self.assertEqual(r["version"], NUEVA)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), NUEVA)
        self.assertEqual(os.readlink(os.path.join(self.base, "anterior")), SEMILLA)   # vuelta atrás disponible
        self.assertTrue(os.path.isdir(os.path.join(self.base, SEMILLA)))
        self.assertEqual((self.instalada()["verificada"], self.instalada()["verificada_anterior"]), (NUEVA, SEMILLA))
        self.assertEqual(motores.version_verificada("omlx"), NUEVA)
        with parches_motores.parchear(motores, "_get_json", Api([release(f"v{NUEVA}"), release(f"v{SEMILLA}")])):
            self.assertEqual(motores.ultima_version("omlx")["version"], NUEVA)   # al día: nada más que instalar

    def test_si_el_humo_falla_se_anota_mala_y_se_sigue_con_la_instalada(self):
        with self.assertRaises(motores.SinMotor):
            motores.instalar("omlx", lambda b: ("fallo", "no arranca"), self.info(NUEVA), marcar_mala=True)
        self.assertEqual(self.malos(), [NUEVA])
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), SEMILLA)
        self.assertNotIn("verificada", self.instalada())
        self.assertEqual(motores.version_verificada("omlx"), SEMILLA)
        self.assertFalse(os.path.lexists(os.path.join(self.base, NUEVA + ".incoming")))
        with parches_motores.parchear(motores, "_get_json", Api([release(f"v{NUEVA}"), release(f"v{SEMILLA}")])):
            self.assertEqual(motores.ultima_version("omlx")["version"], SEMILLA)   # no reintenta la mala en bucle

    def test_si_el_humo_se_aplaza_ni_avanza_ni_se_marca_mala(self):
        with self.assertRaises(motores.Aplazada):
            motores.instalar("omlx", lambda b: ("aplazada", "hay otra prueba"), self.info(NUEVA), marcar_mala=True)
        self.assertEqual(self.malos(), [])
        self.assertNotIn("verificada", self.instalada())
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), SEMILLA)

    def test_una_congelada_no_avanza_ninguna_verificada(self):
        """La congelada solo admite su release: reinstalar la misma no mueve ni la activa ni la verificada."""
        self.entrada = entrada(congelada={"motivo": TestCongelada.MOTIVO})
        self.sembrar(SEMILLA, activa=SEMILLA)
        r = motores.instalar("omlx", lambda b: self.fail("ya estaba instalada"), self.info(SEMILLA))
        self.assertEqual(r["version"], SEMILLA)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), SEMILLA)
        self.assertNotIn("verificada", self.instalada())

    def test_instalar_una_version_mas_antigua_no_baja_la_verificada(self):
        motores.instalar("omlx", lambda b: ("ok", "humo"), self.info(NUEVA))
        motores.instalar("omlx", lambda b: ("ok", "humo"), self.info("1.2.2"))
        self.assertEqual(self.instalada()["verificada"], NUEVA)

    def test_limpiar_no_retira_la_version_que_usa_un_servidor_vivo(self):
        """Un servidor de horas sigue ejecutando su carpeta: subir dos veces seguidas no se la borra."""
        self.sembrar(SEMILLA, "1.2.4", "1.2.5", activa="1.2.5", anterior="1.2.4")
        os.symlink(SEMILLA, os.path.join(self.base, "servidor-antiguo"))
        linea = f"{self.base}/servidor-antiguo/.venv/bin/python {self.base}/actual/.venv/bin/omlx serve --port 1"
        with parches_motores.parchear(motores, "_versiones_en_uso", EN_USO_REAL), \
                parches_motores.parchear(motores, "_listar_procesos", lambda: linea + "\n/usr/bin/otra cosa\n"):
            motores._limpiar("omlx", conservar={"1.2.5", "1.2.4"})
        self.assertTrue(os.path.isdir(os.path.join(self.base, SEMILLA)), "retiró la carpeta de un proceso vivo")
        with parches_motores.parchear(motores, "_versiones_en_uso", EN_USO_REAL), \
                parches_motores.parchear(motores, "_listar_procesos", lambda: "/usr/bin/otra cosa\n"):
            motores._limpiar("omlx", conservar={"1.2.5", "1.2.4"})
        self.assertFalse(os.path.isdir(os.path.join(self.base, SEMILLA)), "sin proceso vivo sí se retira la antigua")
        self.assertTrue(os.path.isdir(os.path.join(self.base, "1.2.4")))

    def test_limpiar_no_retira_nada_si_no_puede_mirar_los_procesos(self):
        self.sembrar(SEMILLA, "1.2.4", "1.2.5", activa="1.2.5", anterior="1.2.4")

        def roto():
            raise OSError("ps no responde")

        with parches_motores.parchear(motores, "_versiones_en_uso", EN_USO_REAL), parches_motores.parchear(motores, "_listar_procesos", roto):
            motores._limpiar("omlx", conservar={"1.2.5", "1.2.4"})
        self.assertTrue(os.path.isdir(os.path.join(self.base, SEMILLA)))


class TestVueltaAtras(Base):
    def test_lo_retirado_por_la_persona_no_lo_reinstala_la_pasada_siguiente(self):
        self.sembrar(SEMILLA, NUEVA, activa=NUEVA, anterior=SEMILLA, verificada=NUEVA, verificada_anterior=SEMILLA)

        class Trabajos:
            def leer(self, jid):
                return {"meta": {"motor": "omlx", "de": NUEVA, "a": SEMILLA}}

            def actualizar(self, *a, **k):
                pass

        r = reversibles._trabajo_motor("j1", Trabajos(), probar=lambda i, b: ("ok", "humo doble"), dormir=lambda s: None)
        self.assertEqual(r["estado"], "completado")
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), SEMILLA)
        self.assertEqual(self.malos(), [NUEVA])
        self.assertEqual(self.instalada()["verificada"], SEMILLA)
        with parches_motores.parchear(motores, "_get_json", Api([release(f"v{NUEVA}"), release(f"v{SEMILLA}")])):
            self.assertEqual(motores.ultima_version("omlx")["version"], SEMILLA)


class TestHumo(unittest.TestCase):
    def test_espera_su_turno_en_el_sitio_y_no_reinstala(self):
        respuestas = iter([("aplazada", "hay otra prueba"), ("aplazada", "se está cargando un modelo"), ("ok", "bien")])
        pausas = []
        r = humo_motores.probar_con_espera("omlx", "/b", dormir=pausas.append, prueba=lambda i, b: next(respuestas))
        self.assertEqual(r, ("ok", "bien"))
        self.assertEqual(pausas, [humo_motores.REINTENTO_HUMO_S] * 2)

    def test_un_fallo_sale_al_instante_y_una_espera_eterna_tiene_techo(self):
        pausas = []
        self.assertEqual(humo_motores.probar_con_espera("omlx", "/b", dormir=pausas.append,
                                                        prueba=lambda i, b: ("fallo", "mal")), ("fallo", "mal"))
        self.assertEqual(pausas, [])
        reloj = iter(range(0, 10_000, 100))
        r = humo_motores.probar_con_espera("omlx", "/b", espera_s=250, dormir=pausas.append, reloj=lambda: next(reloj),
                                           prueba=lambda i, b: ("aplazada", "otra prueba"))
        self.assertEqual(r[0], "aplazada")
        self.assertLessEqual(len(pausas), 4)

    def test_tope_de_la_politica_o_el_de_siempre(self):
        with tempfile.TemporaryDirectory(dir=os.environ["GESTOR_PRUEBA"]) as d:
            ruta = os.path.join(d, "politica.json")
            self.assertEqual(humo_motores.tope_aplazamiento_h(ruta), float(humo_motores.TOPE_APLAZAMIENTO_H))
            for valor, esperado in ((2, 2.0), (0, 6.0), ("x", 6.0)):
                with open(ruta, "w", encoding="utf-8") as f:
                    json.dump({"espera_maxima_con_harness_abierto_h": valor}, f)
                self.assertEqual(humo_motores.tope_aplazamiento_h(ruta), esperado, valor)

    def test_el_aplazamiento_cuenta_pasadas_y_avisa_al_pasar_el_tope(self):
        with mock.patch.object(motores_prueba, "anotar_estado") as anotar:
            a = humo_motores.anotar_aplazamiento("omlx", "1.2.4", "otra prueba", ahora=1000.0, estado={}, tope_h=6)
            self.assertEqual((a["pasadas"], a["avisar"]), (1, False))
            previo = {"aplazada_version": "1.2.4", "aplazada_desde": 1000.0, "aplazadas": 1}
            a = humo_motores.anotar_aplazamiento("omlx", "1.2.4", "otra prueba", ahora=1000.0 + 7 * 3600, estado=previo, tope_h=6)
            self.assertEqual((a["pasadas"], a["avisar"]), (2, True))
            self.assertIn("lleva 7 h", anotar.call_args.kwargs["resultado"])
            a = humo_motores.anotar_aplazamiento("omlx", "1.2.5", "otra", ahora=1000.0 + 8 * 3600, estado=previo, tope_h=6)
            self.assertEqual((a["pasadas"], a["avisar"]), (1, False))   # otra versión empieza de cero


class TestPasada(Base):
    """Dry-run de la pasada horaria con dobles: de 1.2.3 a 1.2.4, o mala y se sigue con la instalada."""

    def setUp(self):
        super().setUp()
        self.sembrar(SEMILLA, activa=SEMILLA)
        self.patch(motores, "_ayuda", lambda *a, **k: None)
        self.patch(motores, "_versiones_en_uso", lambda base: set())
        self.patch(motores, "adoptar_legados", lambda: [])
        self.patch(motores_reconciliar, "_espacio_defecto", lambda ruta: 900 * motores_reconciliar.GIB)
        # La guarda consulta modelos-control igual que en producción. El doble ejecutable responde desde el
        # HOME aislado para que la prueba ejercite esa guarda sin anularla ni lanzar la Brida instalada.
        ctl = os.path.join(self.dir, "modelos-control")
        self.patch(motores_prueba, "CTL", ctl)
        self.ctl_consultado = os.path.join(self.dir, "modelos-control-consultado")
        with open(ctl, "w", encoding="utf-8") as archivo:
            archivo.write("#!/bin/sh\nprintf '%s\\n' '{\"modelos\": [], \"sueltos\": []}'\n"
                          + "touch " + shlex.quote(self.ctl_consultado) + "\n")
        os.chmod(ctl, 0o755)

        def entorno(m, info, etapa, al_progreso=None):
            destino = os.path.join(etapa, m["binario"])
            os.makedirs(os.path.dirname(destino), exist_ok=True)
            with open(destino, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 0\n")
            os.chmod(destino, 0o755)
            return {}

        self.patch(motores, "_instalar_entorno", entorno)
        cargador = importlib.machinery.SourceFileLoader("registrador_canal01", str(BIN / "motores-registro-actualizar"))
        self.registrador = importlib.util.module_from_spec(importlib.util.spec_from_loader("registrador_canal01", cargador))
        cargador.exec_module(self.registrador)
        self.api = Api([release(f"v{NUEVA}"), release(f"v{SEMILLA}")])
        self.patch(motores, "_get_json", self.api)

        self.patch(self.registrador.motores_reconciliar, "autorizado_para_instalar", lambda _ident: (True, None))

    def pasar(self, humo):
        self.patch(humo_motores, "probar_con_espera", humo)
        salida = io.StringIO()
        with contextlib.redirect_stdout(salida):
            self.registrador._pasada()
        return salida.getvalue()

    def estado(self):
        return (util.leer_json(motores_prueba.ESTADO, {}) or {}).get("omlx", {})

    def test_de_la_semilla_a_la_nueva_si_el_humo_pasa(self):
        texto = self.pasar(lambda i, b: ("ok", "humo doble"))
        self.assertIn(f"oMLX: {SEMILLA} → {NUEVA}", texto)
        self.assertTrue(os.path.isfile(self.ctl_consultado), "la guarda no consultó el doble ejecutable")
        self.assertEqual(self.estado()["publicada"], NUEVA)
        self.assertEqual(self.instalada()["verificada"], NUEVA)
        self.assertIn(f"oMLX {NUEVA} al día", self.pasar(lambda i, b: self.fail("no debe probar otra vez")))

    def test_si_el_humo_falla_sigue_con_la_instalada_y_no_entra_en_bucle(self):
        texto = self.pasar(lambda i, b: ("fallo", "oMLX terminó durante el arranque"))
        self.assertIn(f"sigo con {SEMILLA}", texto)
        self.assertEqual(self.malos(), [NUEVA])
        self.assertIn(f"oMLX {SEMILLA} al día", self.pasar(lambda i, b: self.fail("no debe reintentar la mala")))

    def test_si_el_humo_se_aplaza_lo_anota_con_su_antiguedad_sin_marcarla_mala(self):
        texto = self.pasar(lambda i, b: ("aplazada", "hay otra prueba de modelos en curso"))
        self.assertIn(f"sigo con {SEMILLA}", texto)
        self.assertEqual(self.malos(), [])
        self.assertEqual(self.estado()["aplazadas"], 1)
        self.pasar(lambda i, b: ("aplazada", "hay otra prueba de modelos en curso"))
        self.assertEqual(self.estado()["aplazadas"], 2)
        self.pasar(lambda i, b: ("ok", "bien"))
        self.assertEqual(self.estado()["aplazadas"], 0)
        self.assertEqual(self.instalada()["verificada"], NUEVA)

    def test_una_congelada_se_nombra_y_no_se_toca(self):
        self.entrada = entrada(congelada={"motivo": TestCongelada.MOTIVO})
        texto = self.pasar(lambda i, b: self.fail("una congelada no se prueba ni se instala"))
        self.assertIn(f"oMLX {SEMILLA} congelada ({TestCongelada.MOTIVO})", texto)
        self.assertEqual(self.estado()["canal"], motores.CANAL_CONGELADA)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), SEMILLA)


if __name__ == "__main__":
    unittest.main()
