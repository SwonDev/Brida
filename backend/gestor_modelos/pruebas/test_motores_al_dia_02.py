"""Remates de la autoactualización de motores · pruebas.

Cubre: el humo se repite al actualizar un motor; el sello de 24 h se escribe al empezar la
pasada aun si falla; una versión fijada que se queda atrás se muestra con su motivo y no se
aplica sola; y los pines del registro (sd-cpp, splash, comfyui) son válidos.
"""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import shutil
import tempfile
import time
import unittest
from unittest import mock

from gestor_modelos import (
    actualizaciones_elemento as ae,
    autopiloto,
    instalar_motor,
    motores,
    rutas,
    util,
)
from gestor_modelos.pruebas import _parches_motores as parches_motores

REAL = json.loads(json.dumps(motores.registro()))
FECHA_GITHUB = "https://api.github.com/repos/jundot/omlx/releases?per_page=20"
AHORA = 1_800_000_000.0   # época fija: las ventanas se comprueban contra ella, no contra el reloj real


def rueda_omlx(version: str) -> str:
    return f"omlx-{version}-cp312-cp312-macosx_15_0_universal2.whl"


def sha(version: str) -> str:
    return hashlib.sha256(version.encode()).hexdigest()


def release_github(tag: str, version: str, *, prerelease: bool = False) -> dict:
    """Release de GitHub con la forma real del feed de oMLX (verificada)."""
    nombre = rueda_omlx(version)
    return {"tag_name": tag, "draft": False, "prerelease": prerelease,
            "published_at": "2026-12-04T02:23:23Z", "body": "",
            "assets": [{"name": nombre, "digest": f"sha256:{sha(version)}", "size": 1000,
                        "browser_download_url": f"https://github.com/jundot/omlx/releases/download/{tag}/{nombre}"}]}


def rueda_pypi(paquete: str, version: str, digest: str | None = None) -> dict:
    nombre = paquete.replace("-", "_")
    archivo = f"{nombre}-{version}-py3-none-any.whl"
    return {"filename": archivo, "packagetype": "bdist_wheel", "yanked": False, "size": 1000,
            "url": f"https://files.pythonhosted.org/packages/x/{archivo}",
            "digests": {"sha256": digest or sha(version)}, "upload_time_iso_8601": "2026-12-07T00:00:00Z"}


def pypi_agregado(info_version: str, versiones: list[str], paquete: str) -> dict:
    return {"info": {"version": info_version},
            "releases": {v: [rueda_pypi(paquete, v)] for v in versiones}}


def pypi_exacta(paquete: str, version: str, digest: str | None = None) -> dict:
    """El JSON de una versión exacta (canal fijado): trae «urls», no «releases»."""
    return {"info": {"version": version}, "urls": [rueda_pypi(paquete, version, digest)]}


FEED_OMLX = [release_github("v0.8.6rc1", "0.8.6rc1", prerelease=False),
             release_github("v0.8.5", "0.8.5"),
             release_github("v0.8.5rc2", "0.8.5rc2"),
             release_github("v0.8.5.dev1", "0.8.5.dev1"),
             release_github("v0.8.4", "0.8.4"),
             release_github("v0.8.3", "0.8.3")]


def iso(ts: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts))


def lanzador(registro: list):
    """Doble de `subprocess.Popen` para `quizas_actualizar`: graba (argv, kwargs) sin proceso real."""
    def lanzar(argv, **kw):
        registro.append((argv, kw))
    return lanzar


class Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="motores-al-dia-02-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        # Estado fresco por prueba: el registro de elementos (comprobado, última pasada, canales) no se hereda.
        for ruta in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS, ae._ruta_registro()):
            with contextlib.suppress(OSError):
                os.unlink(ruta)
        # Sin red real: toda consulta va al fixture; una URL no esperada revienta la prueba.
        p = mock.patch("urllib.request.urlopen", side_effect=AssertionError("sin red real en las pruebas"))
        p.start()
        self.addCleanup(p.stop)
        self.feed: dict[str, object] = {}

    def patch(self, objeto, nombre, valor):
        p = parches_motores.parchear(objeto, nombre, valor)
        p.start()
        self.addCleanup(p.stop)

    def doblar_get_json(self):
        def ver(url: str):
            if url in self.feed:
                return self.feed[url]
            raise AssertionError(f"consulta no esperada en las pruebas: {url}")
        return ver

    def montar(self, ident: str, instalada: str, entrada: dict | None = None) -> str:
        """Árbol del registro con la versión instalada, su enlace «actual» y su estado en INSTALADOS."""
        entrada = entrada or REAL[ident]
        binario = entrada.get("binario") or f".venv/bin/{ident}"
        base = os.path.join(self.dir, "runtimes", ident)
        carpeta_version = os.path.join(base, instalada)
        os.makedirs(os.path.join(carpeta_version, os.path.dirname(binario)), exist_ok=True)
        ejecutable = os.path.join(carpeta_version, binario)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        enlace = os.path.join(base, "actual")
        if os.path.lexists(enlace):
            os.remove(enlace)
        os.symlink(instalada, enlace)
        inst = util.leer_json(motores.INSTALADOS, {}) or {}
        inst[ident] = {"version": instalada, "versiones": [instalada], "verificada": instalada}
        util.guardar_json(motores.INSTALADOS, inst)
        return base

    def preparar(self, ident: str, instalada: str, entrada: dict | None = None) -> str:
        base = self.montar(ident, instalada, entrada)
        self.patch(motores, "carpeta", lambda _i: base)
        self.patch(motores, "en_nvme", lambda _i: False)
        self.patch(motores, "destino_instalable", lambda _ruta, **_k: True)
        self.patch(motores, "_get_json", self.doblar_get_json())
        self.patch(motores, "_etiquetas_repo", lambda repo: self.feed.get(
            f"https://api.github.com/repos/{repo}/tags?per_page=100", []))
        return base

    def colaboradores(self, humos: list | None = None):
        """Colaboradores de la pasada: humo doblado (y grabado), sin mlx ni nodos reales."""
        def probar_motor(ident):
            def probar(binario):
                if humos is not None:
                    humos.append((ident, binario))
                return ("ok", "humo doblado")
            return probar

        return ae._colaboradores({"probar_motor": probar_motor,
                                  "descubrir_mlx": lambda: [], "estado_mlx": lambda: {},
                                  "pypi_mlx": lambda _p="mlx": {}})


class TestAutopilotoRepiteElHumoAlActualizar(Base):
    """El elemento `prueba` no se marca reutilizado cuando el humo se va a repetir al actualizar."""

    def setUp(self):
        super().setUp()
        self.rutas_doble = type("R", (), {"RUNTIMES": os.path.join(os.environ["GESTOR_PRUEBA"], "runtimes"),
                                          "NVME": rutas.NVME})()

    def b9_real(self):
        return lambda ident: instalar_motor.propuesta(ident, rutas_mod=self.rutas_doble)

    def test_el_humo_no_se_reutiliza_al_actualizar_el_motor(self):
        self.patch(motores, "registro", lambda: {"omlx": REAL["omlx"]})
        self.preparar("omlx", "0.8.4")
        self.feed[FECHA_GITHUB] = FEED_OMLX
        sal = autopiloto.plan({"version_contrato": 1, "objetivo": {"tipo": "motor", "id": "omlx"}}, b9=self.b9_real())
        self.assertEqual(sal["estado"], "listo", sal.get("error"))
        motor = next(e for e in sal["elementos"] if e["id"] == "motor:omlx")
        prueba = next(e for e in sal["elementos"] if e["id"] == "prueba:omlx")
        self.assertFalse(motor["reutilizado"])        # el motor se actualiza a 0.8.5
        self.assertFalse(prueba["reutilizado"])       # El humo se repite al actualizar o instalar


class TestSelloAlEmpezarLaPasada(Base):
    """El sello de 24 h se escribe al empezar la pasada; un fallo persistente no la relanza en cada ronda."""

    def setUp(self):
        super().setUp()
        os.makedirs(os.path.dirname(ae.CERROJO_ELEMENTOS), exist_ok=True)

    def test_el_sello_queda_escrito_aun_si_la_pasada_falla(self):
        self.patch(motores, "registro", lambda: {})

        def mlx_caido():
            raise RuntimeError("mlx caído")

        col = self.colaboradores()
        col["estado_mlx"] = mlx_caido
        with self.assertRaises(RuntimeError):
            ae.automatico(ocioso=True, aplicar_cambios=True, colaboradores=col, ahora=AHORA)
        # El sello se escribió al empezar, antes del fallo: la pasada quedó sellada.
        self.assertEqual((ae._leer().get("ultimo_automatico") or {}).get("fecha"), iso(AHORA))
        # Y la siguiente ronda del vigilante espera la ventana de 24 h en vez de relanzar.
        lanzados: list = []
        self.assertFalse(ae.quizas_actualizar(True, ahora=AHORA + 60, lanzar=lanzador(lanzados)))
        self.assertEqual(lanzados, [])


class TestVersionFijadaAtrasada(Base):
    """Una versión fijada no puede quedarse atrás sin aviso (1.1.5 frente a 1.1.7)."""

    FIJADO = {**REAL["rapid-mlx"], "origen": {
        **REAL["rapid-mlx"]["origen"], "canal": "fijada", "version_fijada": "1.1.5",
        "fijacion": {"motivo": "La versión siguiente no pasa la prueba de este Mac."}}}

    def test_rapid_mlx_fijada_atrasada_se_muestra_con_su_motivo(self):
        self.patch(motores, "registro", lambda: {"rapid-mlx": self.FIJADO})
        self.preparar("rapid-mlx", "1.1.5", self.FIJADO)
        self.feed["https://pypi.org/pypi/rapid-mlx/1.1.5/json"] = pypi_exacta("rapid-mlx", "1.1.5")
        self.feed["https://pypi.org/pypi/rapid-mlx/json"] = pypi_agregado(
            "1.1.7", ["1.1.5", "1.1.6", "1.1.7"], "rapid-mlx")
        ae.comprobar({"categoria": "motor"}, colaboradores=self.colaboradores(), ahora=AHORA)
        comprobado = ae._leer()["comprobado"].get("motor:rapid-mlx") or {}
        self.assertEqual(comprobado.get("estado"), "fijada_atrasada")
        self.assertEqual(comprobado.get("disponible"), "1.1.7")
        self.assertEqual((comprobado.get("info") or {}).get("sha256"), sha("1.1.7"))
        detalle = comprobado.get("detalle") or ""
        self.assertIn("fijada en 1.1.5", detalle)
        self.assertIn("1.1.7", detalle)
        self.assertIn("no pasa la prueba de este Mac", detalle)
        # El estado que consume la pasada y la app (elementos) debe ser fijada_atrasada, no actualización.
        lista = ae.elementos(categoria="motor", colaboradores=self.colaboradores(), ahora=AHORA)
        elm = next(e for e in lista["elementos"] if e["id"] == "motor:rapid-mlx")
        self.assertEqual(elm["estado"], "fijada_atrasada")

    def test_sin_nada_posterior_la_fijada_sigue_al_dia(self):
        self.patch(motores, "registro", lambda: {"rapid-mlx": self.FIJADO})
        self.preparar("rapid-mlx", "1.1.5", self.FIJADO)
        self.feed["https://pypi.org/pypi/rapid-mlx/1.1.5/json"] = pypi_exacta("rapid-mlx", "1.1.5")
        self.feed["https://pypi.org/pypi/rapid-mlx/json"] = pypi_agregado("1.1.5", ["1.1.5"], "rapid-mlx")
        ae.comprobar({"categoria": "motor"}, colaboradores=self.colaboradores(), ahora=AHORA)
        comprobado = ae._leer()["comprobado"].get("motor:rapid-mlx") or {}
        self.assertEqual(comprobado.get("estado"), "al_dia")
        self.assertIsNone(comprobado.get("disponible"))

    def test_un_fallo_de_pypi_en_el_aviso_se_registra(self):
        # Si la detección del desfase falla, la incidencia queda registrada (no en silencio).
        self.patch(motores, "registro", lambda: {"rapid-mlx": self.FIJADO})
        self.preparar("rapid-mlx", "1.1.5", self.FIJADO)
        self.feed["https://pypi.org/pypi/rapid-mlx/1.1.5/json"] = pypi_exacta("rapid-mlx", "1.1.5")

        def pypi_caido(_ident):
            raise RuntimeError("PyPI caído")

        col = self.colaboradores()
        col["desfase_fijada"] = pypi_caido
        sal = ae.comprobar({"categoria": "motor"}, colaboradores=col, ahora=AHORA)
        # El motor sigue al día en su pin, pero el aviso registra la causa.
        comprobado = ae._leer()["comprobado"].get("motor:rapid-mlx") or {}
        self.assertEqual(comprobado.get("estado"), "al_dia")
        problema = next((p for p in sal["problemas"] if p["elemento"] == "motor:rapid-mlx"), None)
        self.assertIsNotNone(problema, "el fallo de PyPI no quedó registrado")
        self.assertIn("PyPI caído", problema["mensaje"])


class TestRegistroFijaLosPines(Base):
    """Addendum: sd-cpp y comfyui llevan versión comprobada, suma y canal válidos en el registro."""

    def test_sd_cpp_y_comfyui_validan_el_esquema(self):
        reg = motores.registro()
        self.assertEqual(motores.version_verificada("sd-cpp"), "master-1221-9e2415c")
        self.assertEqual(reg["comfyui"]["origen"]["version_fijada"], "0.48.0")
        self.assertEqual(reg["comfyui"]["origen"]["ultima_verificada"], "0.48.0")
        # El esquema valida canal, pin y congelación: si un pin está roto, `esquema` falla cerrado.
        self.assertEqual(motores.esquema("sd-cpp")["canal"], "ultima-estable-verificada")
        self.assertEqual(motores.esquema("splash")["canal"], motores.CANAL_ESTABLE)   # sigue la última, sin fijar ninguna
        self.assertEqual(motores.esquema("comfyui")["canal"], "ultima-estable-verificada")


class TestComfyUIDetectaLaUltimaEstable(Base):
    """Addendum: ComfyUI fijada en 0.48.0; el canal github-tag sigue la mayor etiqueta estable."""

    def setUp(self):
        super().setUp()
        motores.limpiar_cache_canal()

    def test_comfyui_detecta_v0480(self):
        self.preparar("comfyui", "0.47.0")
        sha_comfy = "a" * 40
        self.feed["https://api.github.com/repos/Comfy-Org/ComfyUI/tags?per_page=100"] = [
            {"name": "v0.47.0"}, {"name": "v0.48.0"}]
        self.feed["https://api.github.com/repos/Comfy-Org/ComfyUI/releases?per_page=100"] = []
        self.feed["https://api.github.com/repos/Comfy-Org/ComfyUI/commits/v0.48.0"] = {"sha": sha_comfy}
        ultima = motores.ultima_version("comfyui")
        self.assertEqual(ultima["version"], "v0.48.0")
        self.assertEqual(ultima["commit"], sha_comfy)


class TestPinMlxCoherente(Base):
    """DIRECTAS de megakernel-actualizar y el lock de requisitos coinciden en la versión de mlx."""

    def test_directas_y_lock_coinciden_en_mlx(self):
        backend = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        actualizar = open(os.path.join(backend, "bin", "megakernel-actualizar"), encoding="utf-8").read()
        lock = open(os.path.join(backend, "gestor_modelos", "megakernel-requisitos.txt"), encoding="utf-8").read()
        v_directas = re.search(r'DIRECTAS\s*=\s*\[[^\]]*?"mlx==([0-9.]+)"', actualizar)
        self.assertIsNotNone(v_directas, "DIRECTAS de megakernel-actualizar no trae mlx==")
        v_lock = re.search(r"^mlx==([0-9.]+) ", lock, re.M)
        self.assertIsNotNone(v_lock, "el lock no trae mlx==")
        v_metal = re.search(r"^mlx-metal==([0-9.]+) ", lock, re.M)
        self.assertIsNotNone(v_metal, "el lock no trae mlx-metal==")
        self.assertEqual(v_lock.group(1), v_directas.group(1))
        self.assertEqual(v_metal.group(1), v_directas.group(1))


if __name__ == "__main__":
    unittest.main()