"""Los motores se actualizan solos a la última estable compatible.

Comportamiento, no números de versión del día: los fixtures de las API (GitHub y PyPI) tienen la forma real
verificada — oMLX publica `v0.8.6rc1` SIN marcarla como pre-release, MLX-Audio llega a 0.6.10 y mlx-vlm a
0.8.5 — y las entradas de los motores se copian del registro real. Nada de red: la API de GitHub/PyPI es un
doble y `urllib.request.urlopen` también lo es en la compuerta de hash; sin procesos reales (el lanzamiento
del vigilante es un doble inyectable); sin HOME real ni llavero real. La instalación es la real de `motor
instalar` (`motores.instalar`: staging `.incoming`, humo, activación que conserva `anterior`) con el entorno y
el humo doblados; la pasada es la real (`automatico`). Todo bajo el sandbox de pruebas (GESTOR_PRUEBA).
"""
from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import shutil
import sys
import tempfile
import time
import unittest
import importlib.util
from importlib.machinery import SourceFileLoader
from unittest import mock

from gestor_modelos import (
    actualizaciones_elemento as ae,
    autopiloto,
    instalar_motor,
    motores,
    motores_prueba,
    rutas,
    util,
)
from gestor_modelos.pruebas import _parches_motores as parches_motores

LIB = os.environ.get("GESTOR_LIB") or os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
REAL = json.loads(json.dumps(motores.registro()))
PIN_MLX_VLM = str((REAL["mlx-vlm"].get("origen") or {}).get("sha256_rueda") or "")
SHA_MLX_VLM_085 = "7c5220d0d69191fca2c1d26713307002fd1a5cf24d32e740a404ed2dc56010e8"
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


def rueda_pypi(
    paquete: str,
    version: str,
    digest: str | None = None,
    publicada: str = "2026-12-07T00:00:00Z",
) -> dict:
    nombre = paquete.replace("-", "_")
    archivo = f"{nombre}-{version}-py3-none-any.whl"
    return {"filename": archivo, "packagetype": "bdist_wheel", "yanked": False, "size": 1000,
            "url": f"https://files.pythonhosted.org/packages/x/{archivo}",
            "digests": {"sha256": digest or sha(version)}, "upload_time_iso_8601": publicada}


def pypi_agregado(info_version: str, versiones: list[str], paquete: str) -> dict:
    return {"info": {"version": info_version},
            "releases": {v: [rueda_pypi(paquete, v)] for v in versiones}}


def pypi_exacta(
    paquete: str,
    version: str,
    digest: str | None = None,
    publicada: str = "2026-12-07T00:00:00Z",
) -> dict:
    """El JSON de una versión exacta (canal fijado): trae «urls», no «releases»."""
    return {"info": {"version": version}, "urls": [rueda_pypi(paquete, version, digest, publicada)]}


FEED_OMLX = [release_github("v0.8.6rc1", "0.8.6rc1", prerelease=False),   # rc1 sin marcar
             release_github("v0.8.5", "0.8.5"),
             release_github("v0.8.5rc2", "0.8.5rc2"),
             release_github("v0.8.5.dev1", "0.8.5.dev1"),
             release_github("v0.8.4", "0.8.4"),
             release_github("v0.8.3", "0.8.3")]
FEED_OMLX_SOLO_RC = [release_github("v0.8.6rc1", "0.8.6rc1", prerelease=False),
                     release_github("v0.8.5rc2", "0.8.5rc2"),
                     release_github("v0.8.4", "0.8.4")]
PYPI_MLX_AUDIO = pypi_agregado("0.6.10", ["0.6.8", "0.6.9", "0.6.10"], "mlx-audio")
URL_MLX_VLM = "https://pypi.org/pypi/mlx-vlm/json"


def pypi_mlx_vlm(sha256: str = SHA_MLX_VLM_085) -> dict:
    exacta = pypi_exacta("mlx-vlm", "0.8.5", sha256, "2026-12-15T18:49:20.966791Z")
    return {"info": exacta["info"], "releases": {"0.8.5": exacta["urls"]}}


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
        self.dir = tempfile.mkdtemp(prefix="motores-al-dia-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        # Estado fresco por prueba: el registro de elementos (comprobado, última pasada, canales) no se hereda.
        for ruta in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS, motores_prueba.ESTADO,
                     ae._ruta_registro()):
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
        return base

    def doblar_entorno(self):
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


class TestDeteccionUltimaEstable(Base):
    """Cada motor gestionado detecta SOLO la última estable compatible de su canal."""

    def test_omlx_detecta_la_ultima_estable_y_nunca_las_rc(self):
        self.preparar("omlx", "0.8.4")
        self.feed[FECHA_GITHUB] = FEED_OMLX
        ultima = motores.ultima_version("omlx")
        self.assertEqual(ultima["version"], "0.8.5")
        self.assertEqual(ultima["asset"], rueda_omlx("0.8.5"))
        self.assertEqual(ultima["sha256"], sha("0.8.5"))
        # La rc1 del feed real NO viene marcada como pre-release: la excluye el nombre, no el booleano.
        ae.comprobar({"categoria": "motor"}, colaboradores=self.colaboradores())
        comprobado = ae._leer()["comprobado"].get("motor:omlx") or {}
        self.assertEqual(comprobado.get("disponible"), "0.8.5")
        self.assertEqual((comprobado.get("info") or {}).get("sha256"), sha("0.8.5"))

    def test_mlx_audio_detecta_la_ultima_estable_de_pypi(self):
        self.preparar("mlx-audio", "0.6.8", REAL["mlx-audio"])
        self.feed["https://pypi.org/pypi/mlx-audio/json"] = PYPI_MLX_AUDIO
        self.assertEqual(motores.ultima_version("mlx-audio")["version"], "0.6.10")
        ae.comprobar({"categoria": "motor"}, colaboradores=self.colaboradores())
        comprobado = ae._leer()["comprobado"].get("motor:mlx-audio") or {}
        self.assertEqual(comprobado.get("disponible"), "0.6.10")

    def test_mlx_vlm_detecta_la_version_comprobada_del_registro(self):
        # La versión comprobada, la rueda oficial y su hash han de coincidir.
        origen = motores.registro()["mlx-vlm"]["origen"]
        self.assertEqual(origen["ultima_verificada"], "0.8.5")
        self.assertEqual(origen["sha256_rueda"], SHA_MLX_VLM_085)
        self.preparar("mlx-vlm", "0.8.4", REAL["mlx-vlm"])
        self.feed[URL_MLX_VLM] = pypi_mlx_vlm()
        ultima = motores.ultima_version("mlx-vlm")
        self.assertEqual(ultima["version"], "0.8.5")
        self.assertEqual(ultima["sha256"], SHA_MLX_VLM_085)

    def test_con_solo_rc_nuevas_el_canal_no_mueve_el_motor(self):
        self.preparar("omlx", "0.8.4")
        self.feed[FECHA_GITHUB] = FEED_OMLX_SOLO_RC   # lo más nuevo que hay es una rc
        self.assertEqual(motores.ultima_version("omlx")["version"], "0.8.4")


class TestAutopilotoActualizaMotores(Base):
    """Vía `autopiloto`: el autopiloto planifica la actualización de un motor instalado atrasado."""

    def setUp(self):
        super().setUp()
        self.rutas_doble = type("R", (), {"RUNTIMES": os.path.join(os.environ["GESTOR_PRUEBA"], "runtimes"),
                                          "NVME": rutas.NVME})()

    def b9_real(self):
        return lambda ident: instalar_motor.propuesta(ident, rutas_mod=self.rutas_doble)

    def test_planifica_la_actualizacion_del_motor_atrasado(self):
        self.patch(motores, "registro", lambda: {"omlx": REAL["omlx"]})
        self.preparar("omlx", "0.8.4")
        self.feed[FECHA_GITHUB] = FEED_OMLX
        sal = autopiloto.plan({"version_contrato": 1, "objetivo": {"tipo": "motor", "id": "omlx"}}, b9=self.b9_real())
        self.assertEqual(sal["estado"], "listo", sal.get("error"))
        motor = next(e for e in sal["elementos"] if e["id"] == "motor:omlx")
        self.assertFalse(motor["reutilizado"])
        self.assertEqual(motor["version"], "0.8.5")
        self.assertNotIn("version_actual", motor)   # el campo se retiró: ninguna vista del plan lo consume
        self.assertEqual(motor["origen"]["sha256"], sha("0.8.5"))   # el hash de la feed viaja al plan
        self.assertEqual(motor["origen"]["revision"], "0.8.5")
        acciones = [p["accion"] for p in sal["pasos"]]
        self.assertIn("instalar_motor", acciones)
        self.assertTrue(any(p["via"] == "B9" and p["accion"] == "instalar_motor" for p in sal["pasos"]))
        self.assertTrue(sal["requiere_confirmacion"])
        self.assertTrue(any("La versión que ya tienes se conserva" in e for e in sal["efectos"]))
        self.assertNotIn("0.8.6rc1", json.dumps(sal))   # la rc nunca entra en el plan

    def test_reutiliza_el_motor_al_dia(self):
        self.patch(motores, "registro", lambda: {"omlx": REAL["omlx"]})
        self.preparar("omlx", "0.8.5")
        self.feed[FECHA_GITHUB] = FEED_OMLX
        sal = autopiloto.plan({"version_contrato": 1, "objetivo": {"tipo": "motor", "id": "omlx"}}, b9=self.b9_real())
        self.assertEqual(sal["estado"], "listo")
        motor = next(e for e in sal["elementos"] if e["id"] == "motor:omlx")
        self.assertTrue(motor["reutilizado"])
        self.assertEqual(motor["version"], "0.8.5")
        self.assertNotIn("instalar_motor", [p["accion"] for p in sal["pasos"]])

    def test_un_motor_de_servicio_instalado_no_se_actualiza_solo(self):
        # Un motor de gestion «servicio» nunca se toca: se usa y se prueba, ni se actualiza solo.
        entrada = json.loads(json.dumps(REAL["omlx"]))
        entrada["gestion"] = "servicio"
        self.patch(motores, "registro", lambda: {"omlx": entrada})
        self.patch(motores, "instalado", lambda _i: True)
        self.patch(motores, "version_instalada", lambda _i: "0.8.4")
        self.patch(motores, "carpeta", lambda _i: self.dir)
        # Sin feed: si el código pidiera la propuesta de un servicio, el doble de red reventaría.
        g = autopiloto.grafo({"tipo": "motor", "id": "omlx"}, b9=self.b9_real())
        motor = next(e for e in g["elementos"] if e["id"] == "motor:omlx")
        self.assertTrue(motor["reutilizado"])
        self.assertEqual(motor["version"], "0.8.4")

    def test_nunca_baja_ni_repite_con_propuestas_dobladas(self):
        """La decisión del autopiloto, con la propuesta doblada: solo una estable estrictamente posterior."""
        self.patch(motores, "registro", lambda: {"omlx": REAL["omlx"]})
        base = self.preparar("omlx", "0.8.4")
        casos = {
            "misma": "0.8.4",
            "anterior": "0.8.3",
            "rc": "0.8.6rc1",          # nunca una rc, aunque la propuesta la trajera
            "beta": "0.9.0b1",
        }
        for nombre, version in casos.items():
            with self.subTest(caso=nombre):
                prop = {"estado": "preparado", "version": version, "artefacto": rueda_omlx(version),
                        "bytes_artefacto": 1000, "destino": {"ruta": os.path.join(base, version)},
                        "sha256_esperado": sha(version), "commit_esperado": None,
                        "confirmacion": {"requerida": True, "huella": "h", "confirmado": False}}
                g = autopiloto.grafo({"tipo": "motor", "id": "omlx"},
                                     b9=lambda _i, p=prop: dict(p))
                motor = next(e for e in g["elementos"] if e["id"] == "motor:omlx")
                self.assertTrue(motor["reutilizado"], f"{version} no debe actualizarse")
                self.assertEqual(motor["version"], "0.8.4")
        # Una propuesta que falle tampoco bloquea: el motor se reutiliza tal cual.
        g = autopiloto.grafo({"tipo": "motor", "id": "omlx"},
                             b9=lambda _i: {"estado": "error", "error": {"codigo": "red_temporal", "mensaje": "sin red"}})
        motor = next(e for e in g["elementos"] if e["id"] == "motor:omlx")
        self.assertTrue(motor["reutilizado"])
        self.assertEqual(g["bloqueos"], [])


class TestInstalacionReal(Base):
    """Vía de elementos: staging, humo, hash y rollback reales de `motor instalar` en la pasada
    automática."""

    def test_la_actualizacion_instala_con_humo_y_conserva_la_version_anterior(self):
        base = self.preparar("omlx", "0.8.4")
        self.feed[FECHA_GITHUB] = FEED_OMLX
        self.doblar_entorno()
        humos: list = []
        with mock.patch.object(ae, "_autorizada", return_value=(True, None)):
            resumen = ae.automatico(ocioso=True, aplicar_cambios=True,
                                    colaboradores=self.colaboradores(humos), ahora=AHORA)
        self.assertEqual([a["elemento"] for a in resumen["aplicados"]], ["motor:omlx"])
        self.assertEqual(resumen["aplicados"][0]["a"], "0.8.5")
        # Staging y activación reales: la versión nueva está, la anterior se conserva con su carpeta y su enlace.
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "0.8.5")
        self.assertEqual(os.readlink(os.path.join(base, "anterior")), "0.8.4")
        self.assertTrue(os.path.isfile(os.path.join(base, "0.8.5", ".venv", "bin", "omlx")))
        self.assertTrue(os.path.isfile(os.path.join(base, "0.8.4", ".venv", "bin", "omlx")))
        self.assertEqual([p.name for p in os.scandir(base) if p.name.endswith(".incoming")], [])
        # El humo se hizo sobre el binario del staging (`.incoming`), antes de promocionar la versión.
        self.assertEqual(humos, [("omlx", os.path.join(base, "0.8.5.incoming", ".venv", "bin", "omlx"))])
        inst = util.leer_json(motores.INSTALADOS, {}) or {}
        self.assertEqual(inst["omlx"]["version"], "0.8.5")
        self.assertEqual(inst["omlx"]["verificada"], "0.8.5")   # el canal VERIFICADA avanza con el humo
        self.assertIn("0.8.4", inst["omlx"]["versiones"])
        self.assertIn("0.8.5", inst["omlx"]["versiones"])

    def test_un_humo_fallido_conserva_la_version_anterior(self):
        base = self.preparar("omlx", "0.8.4")
        self.feed[FECHA_GITHUB] = FEED_OMLX
        self.doblar_entorno()

        def probar_motor(_ident):
            return lambda _binario: ("malo", "el humo falló a propósito")

        col = ae._colaboradores({"probar_motor": probar_motor,
                                 "descubrir_mlx": lambda: [], "estado_mlx": lambda: {},
                                 "pypi_mlx": lambda _p="mlx": {}})
        with mock.patch.object(ae, "_autorizada", return_value=(True, None)):
            resumen = ae.automatico(ocioso=True, aplicar_cambios=True, colaboradores=col, ahora=AHORA)
        self.assertEqual([f["elemento"] for f in resumen["fallidos"]], ["motor:omlx"])
        self.assertIn("la prueba no pasó", resumen["fallidos"][0]["motivo"])
        # La versión anterior sigue activa; la mala queda anotada y no hay restos de staging.
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "0.8.4")
        self.assertFalse(os.path.lexists(os.path.join(base, "0.8.5")))
        self.assertEqual([p.name for p in os.scandir(base) if p.name.endswith(".incoming")], [])
        self.assertIn("0.8.5", motores.versiones_malas("omlx"))
        inst = util.leer_json(motores.INSTALADOS, {}) or {}
        self.assertEqual(inst["omlx"]["version"], "0.8.4")

    def test_la_pasada_actualiza_los_tres_motores_atrasados_del_caso(self):
        """oMLX 0.8.4→0.8.5, MLX-Audio 0.6.8→0.6.10 y mlx-vlm 0.8.4→0.8.5."""
        bases = {}
        for ident, instalada in (("omlx", "0.8.4"), ("mlx-audio", "0.6.8"), ("mlx-vlm", "0.8.4")):
            entrada = json.loads(json.dumps(REAL[ident]))
            bases[ident] = self.montar(ident, instalada, entrada)
        self.patch(motores, "registro", lambda: {k: json.loads(json.dumps(REAL[k]))
                                                 for k in ("omlx", "mlx-audio", "mlx-vlm")})
        self.patch(motores, "carpeta", lambda i: bases[i])
        self.patch(motores, "en_nvme", lambda _i: False)
        self.patch(motores, "destino_instalable", lambda _ruta, **_k: True)
        self.patch(motores, "_get_json", self.doblar_get_json())
        self.feed[FECHA_GITHUB] = FEED_OMLX
        self.feed["https://pypi.org/pypi/mlx-audio/json"] = PYPI_MLX_AUDIO
        self.feed[URL_MLX_VLM] = pypi_mlx_vlm()
        self.doblar_entorno()
        humos: list = []
        with mock.patch.object(ae, "_autorizada", return_value=(True, None)):
            resumen = ae.automatico(ocioso=True, aplicar_cambios=True,
                                    colaboradores=self.colaboradores(humos), ahora=AHORA)
        aplicados = {a["elemento"]: a["a"] for a in resumen["aplicados"]}
        self.assertEqual(aplicados, {"motor:omlx": "0.8.5", "motor:mlx-audio": "0.6.10", "motor:mlx-vlm": "0.8.5"})
        for ident, nueva, vieja in (("omlx", "0.8.5", "0.8.4"), ("mlx-audio", "0.6.10", "0.6.8"),
                                    ("mlx-vlm", "0.8.5", "0.8.4")):
            base = bases[ident]
            self.assertEqual(os.readlink(os.path.join(base, "actual")), nueva, ident)
            self.assertEqual(os.readlink(os.path.join(base, "anterior")), vieja, ident)
            self.assertTrue(os.path.isfile(os.path.join(base, vieja, REAL[ident]["binario"])), ident)
            self.assertEqual([p.name for p in os.scandir(base) if p.name.endswith(".incoming")], [], ident)
        self.assertEqual(len(humos), 3)

    def test_humo_fallido_de_mlx_vlm_conserva_la_version_anterior(self):
        base = self.preparar("mlx-vlm", "0.8.4", REAL["mlx-vlm"])
        self.feed[URL_MLX_VLM] = pypi_mlx_vlm()
        self.doblar_entorno()

        def probar_motor(_ident):
            return lambda _binario: ("malo", "el humo falló a propósito")

        col = ae._colaboradores({"probar_motor": probar_motor,
                                 "descubrir_mlx": lambda: [], "estado_mlx": lambda: {},
                                 "pypi_mlx": lambda _p="mlx": {}})
        with mock.patch.object(ae, "_autorizada", return_value=(True, None)):
            resumen = ae.automatico(ocioso=True, aplicar_cambios=True, colaboradores=col, ahora=AHORA)

        self.assertEqual([f["elemento"] for f in resumen["fallidos"]], ["motor:mlx-vlm"])
        self.assertIn("la prueba no pasó", resumen["fallidos"][0]["motivo"])
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "0.8.4")
        self.assertFalse(os.path.lexists(os.path.join(base, "0.8.5")))
        self.assertEqual([p.name for p in os.scandir(base) if p.name.endswith(".incoming")], [])
        self.assertIn("0.8.5", motores.versiones_malas("mlx-vlm"))
        inst = util.leer_json(motores.INSTALADOS, {}) or {}
        self.assertEqual(inst["mlx-vlm"]["version"], "0.8.4")

    def test_sin_autorizacion_nada_se_aplica_solo_se_qeda_pendiente(self):
        """El usuario manda: sin la política autorizada por elemento, la pasada solo deja pendiente."""
        self.preparar("omlx", "0.8.4")
        self.feed[FECHA_GITHUB] = FEED_OMLX
        self.doblar_entorno()
        humos: list = []
        resumen = ae.automatico(ocioso=True, aplicar_cambios=True, colaboradores=self.colaboradores(humos), ahora=AHORA)
        self.assertEqual(resumen["aplicados"], [])
        self.assertEqual([p["elemento"] for p in resumen["pendientes"]], ["motor:omlx"])
        self.assertEqual(humos, [])   # sin autorización no se instala ni se prueba nada
        self.assertEqual(os.readlink(os.path.join(self.dir, "runtimes", "omlx", "actual")), "0.8.4")


class TestCompuertaHash(Base):
    """Hash y lock: la compuerta sha256 real rechaza un artefacto que no cuadra."""

    def test_la_compuerta_sha256_de_descarga_rechaza_un_digest_distinto(self):
        contenido = b"rueda de fixture de motores"
        correcto = hashlib.sha256(contenido).hexdigest()
        url = "https://github.com/jundot/omlx/releases/download/v0.8.5/omlx-0.8.5.whl"
        destino = os.path.join(self.dir, "buena.whl")
        with mock.patch("urllib.request.urlopen", return_value=io.BytesIO(contenido)):
            motores._descargar(url, destino, correcto, len(contenido))
        with open(destino, "rb") as f:
            self.assertEqual(f.read(), contenido)
        malo = os.path.join(self.dir, "mala.whl")
        with self.assertRaises(motores.SinMotor) as ctx:
            with mock.patch("urllib.request.urlopen", return_value=io.BytesIO(contenido)):
                motores._descargar(url, malo, "f" * 64, len(contenido))
        self.assertIn("la huella no es la publicada", str(ctx.exception))

    def test_un_pin_desfasado_en_el_registro_frena_la_actualizacion(self):
        """Con el digest fijado en el registro, una propuesta cuyo sha256 no cuadra falla cerrada."""
        self.preparar("mlx-vlm", "0.8.4", REAL["mlx-vlm"])
        self.feed[URL_MLX_VLM] = pypi_mlx_vlm("e" * 64)
        rutas_doble = type("R", (), {"RUNTIMES": os.path.join(os.environ["GESTOR_PRUEBA"], "runtimes"),
                                     "NVME": rutas.NVME})()
        sal = instalar_motor.propuesta("mlx-vlm", rutas_mod=rutas_doble)
        self.assertEqual(sal["estado"], "error")
        self.assertIn("no coincide con el fijado", (sal.get("error") or {}).get("mensaje", ""))
        # Con el digest del registro, la propuesta se prepara y el pin viaja en la huella.
        self.feed[URL_MLX_VLM] = pypi_mlx_vlm()
        sal = instalar_motor.propuesta("mlx-vlm", rutas_mod=rutas_doble)
        self.assertEqual(sal["estado"], "preparado", sal.get("error"))
        self.assertEqual(sal["sha256_esperado"], PIN_MLX_VLM)
        self.assertEqual(sal["version"], "0.8.5")


class TestPasadaDesatendida(Base):
    """La cadena desatendida: la pasada automática del vigilante, como mucho cada 24 h y en seco."""

    def setUp(self):
        super().setUp()
        os.makedirs(os.path.dirname(ae.CERROJO_ELEMENTOS), exist_ok=True)

    def test_sin_ocioso_no_lanza(self):
        lanzados: list = []
        self.assertFalse(ae.quizas_actualizar(False, ahora=AHORA, lanzar=lanzador(lanzados)))
        self.assertEqual(lanzados, [])

    def test_dentro_de_la_ventana_no_lanza(self):
        reg = ae._leer()
        reg["ultimo_automatico"] = {"fecha": iso(AHORA - 3600)}   # hace 1 h
        ae._guardar(reg)
        lanzados: list = []
        self.assertFalse(ae.quizas_actualizar(True, ahora=AHORA, lanzar=lanzador(lanzados)))
        self.assertEqual(lanzados, [])

    def test_lanza_con_ocioso_y_ventana_vencida(self):
        lanzados: list = []
        self.assertTrue(ae.quizas_actualizar(True, ahora=AHORA, lanzar=lanzador(lanzados)))
        self.assertEqual(len(lanzados), 1)
        argv, kw = lanzados[0]
        # La orden completa y en orden: el hijo se lanza con -P (PYTHONPATH no entra en sys.path) y con
        # el cwd privado de Brida, no con /private/tmp compartido.
        self.assertEqual(argv, [sys.executable, "-P", "-B", "-m", "gestor_modelos.actualizaciones_elemento",
                                "automatico", "--aplicar"])
        self.assertTrue(kw["start_new_session"])
        self.assertEqual(kw["cwd"], rutas.cwd_seguro())
        self.assertEqual(len(kw["pass_fds"]), 1)   # el cerrojo viaja al hijo
        self.assertIn("PYTHONPATH", kw["env"])
        # La pasada que el hijo ejecute sella la fecha: la siguiente llamada dentro de la ventana no lanza.
        reg = ae._leer()
        reg["ultimo_automatico"] = {"fecha": iso(AHORA)}
        ae._guardar(reg)
        self.assertFalse(ae.quizas_actualizar(True, ahora=AHORA + 60, lanzar=lanzador(lanzados)))
        self.assertEqual(len(lanzados), 1)

    def test_con_cerrojo_tomado_no_lanza(self):
        import fcntl
        fd = os.open(ae.CERROJO_ELEMENTOS, os.O_WRONLY | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.addCleanup(lambda: (fcntl.flock(fd, fcntl.LOCK_UN), os.close(fd)))
        lanzados: list = []
        self.assertFalse(ae.quizas_actualizar(True, ahora=AHORA, lanzar=lanzador(lanzados)))
        self.assertEqual(lanzados, [])

    def test_el_cli_aplica_solo_con_bandera_o_con_datos(self):
        """El contrato de CLI que usa el vigilante: `--aplicar` (o `aplicar` en los datos) activa la pasada."""
        casos = [(["automatico"], False), (["automatico", "--aplicar"], True),
                 (["automatico", "--aplicar", "--seco"], False)]
        for argv, esperado in casos:
            with self.subTest(argv=argv):
                with mock.patch.object(ae, "automatico", return_value={"estado": "ok"}) as auto:
                    self.assertEqual(ae._main(argv), 0)
                self.assertTrue(auto.call_args.kwargs["aplicar_cambios"] is esperado)
                self.assertTrue(auto.call_args.kwargs["ocioso"])
        # La app lo llama por stdin: `{"aplicar": true}` aplica; sin él, la pasada es en seco.
        with mock.patch.object(ae, "automatico", return_value={"estado": "ok"}) as auto, \
             mock.patch("sys.stdin", io.StringIO(json.dumps({"ocioso": True, "aplicar": True}))):
            self.assertEqual(ae._main(["automatico", "--json-stdin"]), 0)
        self.assertTrue(auto.call_args.kwargs["aplicar_cambios"])


class TestCableadoVigilante(unittest.TestCase):
    """El vigilante cablea la pasada: solo con todo ocioso, y cada parte falla por su cuenta."""

    @classmethod
    def setUpClass(cls):
        _cargador = SourceFileLoader(
            "modelos_vigilante_motores_al_dia", os.path.join(LIB, "bin", "modelos-vigilante"))
        cls.vg = importlib.util.module_from_spec(
            importlib.util.spec_from_loader("modelos_vigilante_motores_al_dia", _cargador))
        _cargador.exec_module(cls.vg)

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="cableado-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.dir, True)
        parches = [
            mock.patch.object(self.vg, "DIR", self.dir),
            mock.patch.object(self.vg, "log"),
            mock.patch.object(self.vg, "cargar_json", side_effect=lambda _ruta, defecto: defecto),
            mock.patch("gestor_modelos.hardware.anotar_wired_reposo"),
            mock.patch("gestor_modelos.descargas.revisar", return_value=False),
            mock.patch("gestor_modelos.novedades.quizas_recoger_x", return_value=False),
            mock.patch("gestor_modelos.descubrir_x.quizas_recoger", return_value=False),
            mock.patch("gestor_modelos.actualizaciones.quizas_comprobar", return_value=False),
            mock.patch("gestor_modelos.motores_integrados.quizas_integrar", return_value=False),
        ]
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        self.pasada = mock.patch("gestor_modelos.actualizaciones_elemento.quizas_actualizar").start()
        self.addCleanup(mock.patch.stopall)

    def _extras(self, modelos):
        self.vg.extras_v2({"avisos": {}}, {"modelos": modelos, "sueltos": [], "wired_gib": 0})

    def test_lanza_la_pasada_con_todo_ocioso(self):
        self.pasada.return_value = True
        self._extras([])
        self.pasada.assert_called_once_with(True)
        self.assertTrue(any("pongo al día los motores" in str(c)
                            for c in self.vg.log.call_args_list))

    def test_no_lanza_con_trabajo_en_curso(self):
        self._extras([{"activo": False, "trabajando": True}])
        self.pasada.assert_called_once_with(False)

    def test_un_fallo_en_la_pasada_no_tumba_los_extras(self):
        self.pasada.side_effect = OSError("el cerrojo no responde")
        self._extras([])   # el error se registra y la pasada sigue
        self.assertTrue(any("actualizaciones-elemento" in str(c) for c in self.vg.log.call_args_list))


if __name__ == "__main__":
    unittest.main()
