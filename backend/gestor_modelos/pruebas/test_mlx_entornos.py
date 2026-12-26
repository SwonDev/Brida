"""Pruebas de MLX por entorno (pines, candidata, veredicto, cambio atómico y vigía de mejoras).

Son deterministas y no tocan la biblioteca ni el estado real: todo ocurre en carpetas temporales y con
respuestas inyectadas (PyPI, GitHub, la sonda y el lsof).
"""
from __future__ import annotations

import shutil
import sys
import tempfile
import unittest
from pathlib import Path

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))

from gestor_modelos import mlx_entornos as mlx  # noqa: E402

AHORA = 1795848922.0  # Fecha de referencia fija
HORA = 3600


def iso(segundos_antes: float) -> str:
    from datetime import datetime, timezone

    return datetime.fromtimestamp(AHORA - segundos_antes, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000000Z")


def rueda(version: str, py: str = "312", hace_h: float = 50) -> dict:
    return {
        "filename": f"mlx-{version}-cp{py}-cp{py}-macosx_14_0_arm64.whl",
        "url": f"https://files.example/mlx-{version}.whl",
        "digests": {"sha256": "ab" * 32},
        "upload_time_iso_8601": iso(hace_h * HORA),
        "yanked": False,
    }


def pypi(**versiones) -> dict:
    """versiones: {"0.32.5": [rueda(...)] } o None para versiones sin ruedas."""
    return {"releases": {v: ([rueda(v)] if f is None else f) for v, f in versiones.items()}}


def crear_entorno(raiz: Path, py: str = "3.12", mlx_version: str = "0.32.4",
                  dists: dict[str, tuple[str, list[str]]] | None = None) -> Path:
    sp = raiz / "lib" / f"python{py}" / "site-packages"
    sp.mkdir(parents=True)
    (raiz / "bin").mkdir()
    (raiz / "bin" / "python").write_text("")
    todas = {"mlx": (mlx_version, [])} | (dists or {})
    for nombre, (version, requiere) in todas.items():
        carpeta = sp / f"{nombre.replace('-', '_')}-{version}.dist-info"
        carpeta.mkdir()
        lineas = ["Metadata-Version: 2.1", f"Name: {nombre}", f"Version: {version}"]
        lineas += [f"Requires-Dist: {r}" for r in requiere]
        (carpeta / "METADATA").write_text("\n".join(lineas) + "\n")
    return sp


class PinesYDescubrimiento(unittest.TestCase):
    def setUp(self):
        import gestor_modelos.mlx_entornos as mlx_mod
        self.tmp = Path(tempfile.mkdtemp(prefix="mlx-t31-"))
        self._config_real = mlx_mod.CONFIG_RUTA
        mlx_mod.CONFIG_RUTA = self.tmp / "mlx-entornos.json"

    def tearDown(self):
        import gestor_modelos.mlx_entornos as mlx_mod
        mlx_mod.CONFIG_RUTA = self._config_real
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_pin_de_mtplx_se_lee_y_el_marcador_linux_se_ignora(self):
        sp = crear_entorno(self.tmp / "tool", dists={"mtplx": ("2.13.3", [
            'mlx==0.32.2; sys_platform == "darwin" and platform_machine == "arm64"',
            'mlx[cuda13]==0.32.2; sys_platform == "linux"',
            'mlx-lm<0.32,>=0.31; sys_platform == "darwin" and platform_machine == "arm64"',
        ])})
        e = mlx._entorno(sp)
        self.assertEqual(e.pines, (("==0.32.2", "mtplx"),))

    def test_mlx_no_se_fija_a_si_mismo_ni_a_mlx_metal(self):
        sp = crear_entorno(self.tmp / "v", mlx_version="0.32.4",
                           dists={"mlx-metal": ("0.32.4", [])})
        (sp / "mlx-0.32.4.dist-info" / "METADATA").write_text(
            "Metadata-Version: 2.1\nName: mlx\nVersion: 0.32.4\n"
            'Requires-Dist: mlx-metal==0.32.4; platform_system == "Darwin"\n')
        self.assertEqual(mlx._entorno(sp).pines, ())

    def test_descubre_venv_con_mlx_y_omite_cachés_y_entornos_sin_mlx(self):
        crear_entorno(self.tmp / "runtimes" / "omlx" / ".venv", py="3.12", mlx_version="0.32.5")
        crear_entorno(self.tmp / "cache" / ".cache" / "uv" / "x", py="3.12", mlx_version="0.30.0")
        sin_mlx = self.tmp / "runtimes" / "otro" / "lib" / "python3.12" / "site-packages"
        sin_mlx.mkdir(parents=True)
        encontrados = mlx.descubrir([self.tmp / "runtimes", self.tmp / "cache"])
        self.assertEqual([(e.py, e.mlx, e.etiqueta_cp) for e in encontrados], [("3.12", "0.32.5", "cp312")])
        self.assertTrue(encontrados[0].id.endswith("omlx/.venv"))


class DecisionDeCandidata(unittest.TestCase):
    def entorno(self, mlx_version="0.32.4", pines=(), py="3.12") -> mlx.Entorno:
        return mlx.Entorno(id="t", raiz="/t", sp="/t/sp", python="/t/bin/python", py=py,
                           mlx=mlx_version, pines=tuple(pines))

    def test_pin_que_bloquea_la_estable_nueva_no_es_una_candidata(self):
        d = mlx.decidir(self.entorno("0.32.2", pines=(("==0.32.2", "mtplx"),)),
                        pypi(**{"0.32.2": None, "0.32.5": None}), AHORA)
        self.assertEqual(d.estado, "bloqueada_por_pin")
        self.assertEqual(d.mas_nueva, "0.32.5")
        self.assertIn("==0.32.2", d.bloqueo)
        self.assertIn("mtplx", d.bloqueo)

    def test_candidata_madura_con_rueda_y_sha_publicados(self):
        d = mlx.decidir(self.entorno("0.32.4"), pypi(**{"0.32.4": None, "0.32.5": None}), AHORA)
        self.assertEqual((d.estado, d.version), ("candidata", "0.32.5"))
        self.assertEqual(d.sha256, "ab" * 32)
        self.assertTrue(d.url.endswith("mlx-0.32.5.whl"))

    def test_menos_de_24_h_desde_la_publicacion_espera(self):
        d = mlx.decidir(self.entorno("0.32.4"), pypi(**{"0.32.5": [rueda("0.32.5", hace_h=2)]}), AHORA)
        self.assertEqual((d.estado, d.version), ("esperando_edad", "0.32.5"))

    def test_una_prerelease_nunca_se_propone(self):
        d = mlx.decidir(self.entorno("0.32.5"), pypi(**{"0.33.0rc1": None}), AHORA)
        self.assertEqual(d.estado, "al_dia")

    def test_sin_rueda_para_la_version_de_python_no_hay_candidata(self):
        d = mlx.decidir(self.entorno("0.32.4", py="3.12"),
                        {"releases": {"0.32.5": [rueda("0.32.5", py="313")]}}, AHORA)
        self.assertEqual(d.estado, "sin_wheel")

    def test_la_mas_nueva_compatible_aunque_una_mas_nueva_bloqueada(self):
        d = mlx.decidir(self.entorno("0.32.3", pines=(("<0.33", "laya_mlx"),)),
                        pypi(**{"0.32.4": None, "0.32.5": None, "0.33.0": None}), AHORA)
        self.assertEqual((d.estado, d.version), ("candidata", "0.32.5"))

    def test_al_dia_si_no_hay_nada_mas_nuevo(self):
        self.assertEqual(mlx.decidir(self.entorno("0.32.5"), pypi(**{"0.32.5": None}), AHORA).estado, "al_dia")


class Veredicto(unittest.TestCase):
    base = {"ok": True, "mlx": "0.32.4", "causal_ms": 10.0, "packed_ms": 20.0,
            "lm_sha": "h1", "lm_tok_s": 100.0}

    def nueva(self, **cambios):
        datos = {**self.base, "mlx": "0.32.5", "maxdiff_causal": 0.0, "maxdiff_packed": 0.0}
        datos.update(cambios)
        return datos

    def test_apto_si_no_empeora_y_los_tokens_coinciden(self):
        apto, razones = mlx.veredicto(self.base, self.nueva())
        self.assertTrue(apto, razones)

    def test_no_apto_si_la_sombra_no_arranca(self):
        apto, razones = mlx.veredicto(self.base, {"ok": False, "error": "ImportError: x"})
        self.assertFalse(apto)
        self.assertEqual([r["codigo"] for r in razones], ["no_arranca"])

    def test_no_apto_si_la_velocidad_empeora_mas_del_diez_por_ciento(self):
        apto, razones = mlx.veredicto(self.base, self.nueva(causal_ms=12.0))
        self.assertFalse(apto)
        self.assertIn("causal_mas_lenta", [r["codigo"] for r in razones])

    def test_no_apto_si_los_tokens_greedy_cambian(self):
        apto, razones = mlx.veredicto(self.base, self.nueva(lm_sha="otro"))
        self.assertFalse(apto)
        self.assertIn("salida_distinta", [r["codigo"] for r in razones])

    def test_no_apto_si_la_diferencia_numerica_supera_la_tolerancia(self):
        apto, _ = mlx.veredicto(self.base, self.nueva(maxdiff_packed=0.02))
        self.assertFalse(apto)

    def test_sin_modelo_de_lenguaje_basta_con_sdpa(self):
        sin_lm = {"ok": True, "mlx": "0.32.4", "causal_ms": 10.0, "packed_ms": 20.0}
        apto, _ = mlx.veredicto(sin_lm, {"ok": True, "mlx": "0.32.5", "causal_ms": 9.0, "packed_ms": 19.0,
                                         "maxdiff_causal": 0.0, "maxdiff_packed": 0.0})
        self.assertTrue(apto)


class CambioAtomico(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="mlx-cambio-"))
        self.sp = self.tmp / "sp"
        self.origen = self.tmp / "sombra"
        for raiz, texto, version in ((self.sp, "viejo", "0.32.4"), (self.origen, "nuevo", "0.32.5")):
            (raiz / "mlx").mkdir(parents=True)
            (raiz / "mlx" / "v.txt").write_text(texto)
            (raiz / f"mlx-{version}.dist-info").mkdir()
            (raiz / f"mlx_metal-{version}.dist-info").mkdir()
        (self.sp / "mlx_lm-0.32.2.dist-info").mkdir()  # no es de MLX: no se toca

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_cambia_las_piezas_guarda_la_anterior_y_vuelve(self):
        mlx.cambiar_piezas(self.sp, self.origen, "0.32.4", verificar=lambda: True)
        self.assertEqual((self.sp / "mlx" / "v.txt").read_text(), "nuevo")
        self.assertEqual((self.sp / ".mlx-anterior-0.32.4" / "mlx" / "v.txt").read_text(), "viejo")
        self.assertTrue((self.sp / "mlx_lm-0.32.2.dist-info").is_dir())
        self.assertFalse((self.origen / "mlx").exists())

        mlx.volver(self.sp, verificar=lambda: True)
        self.assertEqual((self.sp / "mlx" / "v.txt").read_text(), "viejo")

    def test_si_la_verificacion_falla_se_deshace_solo(self):
        with self.assertRaises(RuntimeError):
            mlx.cambiar_piezas(self.sp, self.origen, "0.32.4", verificar=lambda: False)
        self.assertEqual((self.sp / "mlx" / "v.txt").read_text(), "viejo")
        self.assertEqual((self.origen / "mlx" / "v.txt").read_text(), "nuevo")
        self.assertFalse((self.sp / ".mlx-anterior-0.32.4").exists())

    def test_solo_queda_una_copia_anterior(self):
        (self.sp / ".mlx-anterior-0.32.1").mkdir()
        mlx.cambiar_piezas(self.sp, self.origen, "0.32.4", verificar=lambda: True)
        self.assertFalse((self.sp / ".mlx-anterior-0.32.1").exists())


class ProcesosConMlx(unittest.TestCase):
    def test_lsof_devuelve_pids_que_mapean_piezas_de_mlx(self):
        salida = "p21781\nn/x/mlx/core.cpython-312-darwin.so\nn/x/mlx/lib/libmlx.dylib\np623\nn/x/laya_mlx/a.py\n"
        self.assertEqual(mlx.pids_con_archivos(salida, "/mlx/"), [21781])


class VigiaDeMejoras(unittest.TestCase):
    def gh(self, respuestas: dict):
        def pedir(ruta: str):
            for clave, valor in respuestas.items():
                if ruta.startswith(clave):
                    return valor
            return {}
        return pedir

    def test_pr_fusionado_se_reconoce(self):
        m = mlx.MEJORAS[0]
        r = mlx.evaluar_mejora(m, self.gh({"repos/ml-explore/mlx/pulls": {
            "merged_at": "2026-12-01T00:00:00Z", "html_url": "u"}}))
        self.assertEqual(r["estado"], "fusionada")

    def test_pr_cerrado_con_sucesor_fusionado_se_reconoce(self):
        m = mlx.MEJORAS[0]
        r = mlx.evaluar_mejora(m, self.gh({
            "repos/ml-explore/mlx/pulls": {"state": "closed", "merged_at": None},
            "search/issues": {"items": [{"number": 5001, "title": "[Metal] Skip fully-masked KV tiles in SDPA",
                                         "closed_at": "2026-12-02T00:00:00Z", "html_url": "s"}]},
        }))
        self.assertEqual((r["estado"], r["pr"]), ("sucesor", 5001))

    def test_release_con_la_mejora_marca_publicada_con_su_version(self):
        m = mlx.MEJORAS[0]
        r = mlx.evaluar_mejora(m, self.gh({
            "repos/ml-explore/mlx/pulls": {"state": "closed", "merged_at": None},
            "search/issues": {"items": []},
            "repos/ml-explore/mlx/releases": [
                {"tag_name": "v0.33.0", "prerelease": False, "published_at": "2026-12-05T00:00:00Z",
                 "body": "Metal: skip fully masked tiles in SDPA prefill", "html_url": "r"}],
        }))
        self.assertEqual((r["estado"], r["version"]), ("publicada", "0.33.0"))

    def test_sin_novedad_queda_pendiente(self):
        m = mlx.MEJORAS[0]
        r = mlx.evaluar_mejora(m, self.gh({"repos/ml-explore/mlx/pulls": {"state": "closed", "merged_at": None},
                                           "search/issues": {"items": []},
                                           "repos/ml-explore/mlx/releases": []}))
        self.assertEqual(r["estado"], "pendiente")


class VentanaOciosa(unittest.TestCase):
    def test_generacion_en_marcha_aplaza_la_pasada_entera(self):
        tmp = Path(tempfile.mkdtemp(prefix="mlx-pasada-"))
        try:
            llamadas = []
            estado = mlx.pasada(lambda m: llamadas.append(m), estado_dir=tmp,
                                ventana=lambda: ("2 procesos de generación", None), ahora=AHORA)
            self.assertEqual(estado["estado"], "espera")
            self.assertEqual(estado["entornos"], [])
            self.assertIn("generación", estado["motivo"])
            self.assertTrue(llamadas)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_ventana_limpia_no_impide_nada(self):
        self.assertEqual(mlx.ventana_ociosa(procesos=0, memoria_libre_gib=40), (None, None))

    def test_poca_memoria_libre_aplaza_la_pasada(self):
        motivo, _ = mlx.ventana_ociosa(procesos=0, memoria_libre_gib=12.5)
        self.assertIn("12,5 GB", motivo)


class PinesDelMantenedor(unittest.TestCase):
    def test_el_pin_de_megakernel_se_suma_a_los_declarados(self):
        import json as _json
        tmp = Path(tempfile.mkdtemp(prefix="mlx-mant-"))
        real = mlx.CONFIG_RUTA
        try:
            sp = crear_entorno(tmp / "mk" / ".venv")
            clave = str(tmp / "mk" / ".venv")
            config = tmp / "mlx-entornos.json"
            config.write_text(_json.dumps({"pines_mantenedor": {clave: [["==0.32.4", "megakernel-actualizar"]]}}))
            mlx.CONFIG_RUTA = config
            e = mlx._entorno(sp)
            self.assertEqual(e.pines, (("==0.32.4", "megakernel-actualizar"),))
            self.assertEqual(mlx.decidir(e, pypi(**{"0.32.5": None}), AHORA).estado, "bloqueada_por_pin")
        finally:
            mlx.CONFIG_RUTA = real
            shutil.rmtree(tmp, ignore_errors=True)


class ResumenParaBrida(unittest.TestCase):
    def test_motores_expone_el_ultimo_estado_mlx_sin_recalcular(self):
        from gestor_modelos import estado_sistema

        resumen = estado_sistema._resumen_mlx(leer_estado=lambda: {
            "estado": "lista", "generado": 1.0, "entornos": [{"id": "~/x/.venv", "mlx": "0.32.4"}],
            "mejoras": [{"id": "mlx-4983", "estado": "pendiente"}]})
        self.assertEqual(resumen["estado"], "lista")
        self.assertEqual(resumen["entornos"][0]["mlx"], "0.32.4")
        self.assertEqual(resumen["mejoras"][0]["id"], "mlx-4983")

    def test_razones_de_entornos_se_normalizan_a_cadenas(self):
        from gestor_modelos import estado_sistema

        resumen = estado_sistema._resumen_mlx(leer_estado=lambda: {
            "estado": "lista", "generado": 1.0,
            "entornos": [
                {"id": "a", "mlx": "0.32.4", "razones": ["a sin razón",
                                                        {"codigo": "causal_mas_lenta", "detalle": "12 ms"},
                                                        {"codigo": "salida_distinta"}]},
                {"id": "b", "mlx": "0.32.2", "razones": ["formato viejo"]},
            ],
            "mejoras": []})
        self.assertEqual(resumen["entornos"][0]["razones"],
                         ["a sin razón", "causal_mas_lenta: 12 ms", "salida_distinta"])
        self.assertEqual(resumen["entornos"][1]["razones"], ["formato viejo"])
        for e in resumen["entornos"]:
            self.assertTrue(all(isinstance(r, str) for r in e["razones"]))

    def test_sin_estado_muestra_sin_datos_y_no_falla(self):
        from gestor_modelos import estado_sistema

        def roto():
            raise OSError("no existe")

        resumen = estado_sistema._resumen_mlx(leer_estado=roto)
        self.assertEqual((resumen["estado"], resumen["entornos"], resumen["mejoras"]), ("sin datos", [], []))


class VarianteDeRueda(unittest.TestCase):
    """pip elige la etiqueta macOS más alta que no supera al host; una sombra con la más antigua va 2× más lenta."""

    def archivos(self, *tags: str) -> list[dict]:
        return [{"filename": f"mlx-0.32.5-cp312-cp312-macosx_{t}_arm64.whl", "url": f"u{t}",
                 "digests": {"sha256": "cd" * 32}, "upload_time_iso_8601": iso(50 * HORA)} for t in tags]

    def test_elige_la_variante_mas_alta_que_no_supera_al_host(self):
        r = mlx.rueda_mlx(self.archivos("14_0", "26_0", "27_0"), "0.32.5", "cp312", host=(27, 2))
        self.assertTrue(r["filename"].endswith("macosx_27_0_arm64.whl"))

    def test_en_un_host_mas_antiguo_usa_la_variante_que_le_corresponde(self):
        r = mlx.rueda_mlx(self.archivos("14_0", "26_0", "27_0"), "0.32.5", "cp312", host=(26, 4))
        self.assertTrue(r["filename"].endswith("macosx_26_0_arm64.whl"))

    def test_sin_variante_compatible_no_hay_rueda(self):
        self.assertIsNone(mlx.rueda_mlx(self.archivos("27_0"), "0.32.5", "cp312", host=(14, 0)))


class MejoraSinFalsosPositivos(unittest.TestCase):
    def gh(self, releases: list[dict]):
        def pedir(ruta: str):
            if ruta.startswith("repos/ml-explore/mlx/pulls"):
                return {"state": "closed", "merged_at": None}
            if ruta.startswith("search/issues"):
                return {"items": []}
            return releases
        return pedir

    def test_notas_con_sdpa_y_mask_pero_sin_la_mejora_no_cuentan(self):
        m = mlx.MEJORAS[0]
        notas = {"tag_name": "v0.32.5", "prerelease": False, "published_at": "2026-11-25T00:00:00Z",
                 "body": "* Run the vector SDPA kernels at head_dim 256 on CUDA\n* masked fill fix in SDPA"}
        self.assertEqual(mlx.evaluar_mejora(m, self.gh([notas]))["estado"], "pendiente")

    def test_la_referencia_a_la_pr_4983_si_cuenta(self):
        m = mlx.MEJORAS[0]
        notas = {"tag_name": "v0.33.0", "prerelease": False, "published_at": "2026-12-05T00:00:00Z",
                 "body": "* [Metal] Skip fully-masked KV tiles https://github.com/ml-explore/mlx/pull/4983"}
        r = mlx.evaluar_mejora(m, self.gh([notas]))
        self.assertEqual((r["estado"], r["version"]), ("publicada", "0.33.0"))


class VetoCaduca(unittest.TestCase):
    def test_un_no_apto_bloquea_24_h_y_luego_se_vuelve_a_medir(self):
        vetos = {"x": {"0.32.5": {"razon": "salida_distinta", "fecha": AHORA - 3600}}}
        self.assertEqual(mlx.vetada(vetos, "x", "0.32.5", AHORA), "salida_distinta")
        self.assertIsNone(mlx.vetada(vetos, "x", "0.32.5", AHORA + 25 * HORA))
        self.assertIsNone(mlx.vetada(vetos, "x", "0.32.6", AHORA))


class DecidirConRondas(unittest.TestCase):
    def ronda(self, causal: float, packed: float = 1.0, **extra) -> dict:
        return {"ok": True, "mlx": "x", "causal_ms": causal, "packed_ms": packed, **extra}

    def test_retraso_sistematico_en_las_tres_rondas_es_no_apto(self):
        bases = [self.ronda(0.50), self.ronda(0.51), self.ronda(0.49)]
        nuevas = [self.ronda(0.75, maxdiff_causal=0.0, maxdiff_packed=0.0) for _ in range(3)]
        estado, razones = mlx.decidir_prueba(bases, nuevas)
        self.assertEqual(estado, "no_apto")
        self.assertIn("causal_mas_lenta", [r["codigo"] for r in razones])

    def test_medidas_dispersas_son_inconcluso_y_no_veta(self):
        bases = [self.ronda(0.50), self.ronda(0.90), self.ronda(0.50)]
        nuevas = [self.ronda(0.50, maxdiff_causal=0.0, maxdiff_packed=0.0) for _ in range(3)]
        estado, razones = mlx.decidir_prueba(bases, nuevas)
        self.assertEqual(estado, "inconcluso")
        self.assertEqual(razones[0]["codigo"], "medidas_inestables")

    def test_ruido_pequeno_con_mismos_resultados_es_apto(self):
        bases = [self.ronda(0.50), self.ronda(0.52), self.ronda(0.51)]
        nuevas = [self.ronda(0.49, maxdiff_causal=0.0, maxdiff_packed=0.0),
                  self.ronda(0.50), self.ronda(0.52)]
        self.assertEqual(mlx.decidir_prueba(bases, nuevas)[0], "apto")

    def test_tokens_distintos_son_no_apto_aunque_sea_rapido(self):
        bases = [self.ronda(0.50, lm_sha="a", lm_tok_s=100.0)] + [self.ronda(0.50) for _ in range(2)]
        nuevas = [self.ronda(0.40, lm_sha="b", lm_tok_s=120.0, maxdiff_causal=0.0, maxdiff_packed=0.0)] + \
                 [self.ronda(0.40) for _ in range(2)]
        self.assertEqual(mlx.decidir_prueba(bases, nuevas)[0], "no_apto")

    def test_una_ronda_que_no_arranca_es_no_apto(self):
        bases = [self.ronda(0.5) for _ in range(3)]
        nuevas = [{"ok": False, "error": "ImportError"}, self.ronda(0.5), self.ronda(0.5)]
        self.assertEqual(mlx.decidir_prueba(bases, nuevas)[0], "no_apto")


class VigiaSinGastarGitHub(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="mlx-vigia-"))

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_no_consulta_github_antes_de_seis_horas(self):
        mlx._guardar(self.tmp / "mejoras.json", [{"id": "mlx-4983", "estado": "pendiente", "visto": AHORA - HORA}])
        llamadas = []
        salida = mlx.vigilar_mejoras(lambda m: None, estado_dir=self.tmp,
                                     gh=lambda ruta: llamadas.append(ruta) or {}, ahora=AHORA)
        self.assertEqual(llamadas, [])
        self.assertEqual(salida[0]["estado"], "pendiente")

    def test_limite_de_github_conserva_el_ultimo_estado(self):
        import urllib.error

        mlx._guardar(self.tmp / "mejoras.json", [{"id": "mlx-4983", "estado": "pendiente", "visto": AHORA - 7 * HORA}])

        def limitada(ruta):
            raise urllib.error.HTTPError(ruta, 403, "rate limit exceeded", None, None)

        salida = mlx.vigilar_mejoras(lambda m: None, estado_dir=self.tmp, gh=limitada, ahora=AHORA)
        self.assertEqual(salida[0]["estado"], "pendiente")
        self.assertIn("límite", salida[0]["detalle"])

    def test_error_sin_estado_previo_se_reintenta_en_la_siguiente_pasada(self):
        def caida(ruta):
            raise OSError("sin red")

        primera = mlx.vigilar_mejoras(lambda m: None, estado_dir=self.tmp, gh=caida, ahora=AHORA)
        self.assertEqual(primera[0]["estado"], "error")
        llamadas = []
        mlx.vigilar_mejoras(lambda m: None, estado_dir=self.tmp,
                            gh=lambda ruta: llamadas.append(ruta) or {}, ahora=AHORA + HORA)
        self.assertTrue(llamadas)

    def test_mejora_publicada_se_mide_una_vez_por_version(self):
        publicada = {"tag_name": "v0.33.0", "prerelease": False, "published_at": "2026-12-05T00:00:00Z",
                     "body": "* [Metal] Skip fully-masked KV tiles https://github.com/ml-explore/mlx/pull/4983"}
        llamadas = []

        def gh(ruta):
            if ruta.startswith("repos/ml-explore/mlx/pulls"):
                return {"state": "closed", "merged_at": None}
            if ruta.startswith("search/issues"):
                return {"items": []}
            return [publicada]

        def medir(version):
            llamadas.append(version)
            return {"version": version, "factor_causal": 1.8, "ok": True}

        salida = mlx.vigilar_mejoras(lambda m: None, estado_dir=self.tmp, gh=gh, ahora=AHORA, benchmark=medir)
        self.assertEqual(salida[0]["medida"]["factor_causal"], 1.8)
        self.assertEqual(llamadas, ["0.33.0"])
        mlx._guardar(self.tmp / "mejoras.json", [{**salida[0], "visto": AHORA - 7 * HORA}])
        mlx.vigilar_mejoras(lambda m: None, estado_dir=self.tmp, gh=gh, ahora=AHORA + 7 * HORA, benchmark=medir)
        self.assertEqual(llamadas, ["0.33.0"])


class DescargarYProcesos(unittest.TestCase):
    """La URL de PyPI y el lsof no se leen sin control: Solo host oficial HTTPS; el lsof se mapea por proceso."""

    def test_url_no_permitida_se_rechaza_antes_de_pedir(self):
        with self.assertRaises(ValueError):
            mlx._descargar("http://files.pythonhosted.org/x.whl", "/tmp/x", "00" * 32)
        with self.assertRaises(ValueError):
            mlx._descargar("https://evil.example/x.whl", "/tmp/x", "00" * 32)

    def test_sha_mismatch_lanza_value_error(self):
        import io

        class _Resp:
            def __init__(self, data):
                self._buf = io.BytesIO(data)

            def read(self, n=-1):
                return self._buf.read(n)

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

        tmp = Path(tempfile.mkdtemp(prefix="mlx-sha-"))
        try:
            destino = tmp / "x.whl"
            with self.assertRaises(ValueError):
                mlx._descargar("https://files.pythonhosted.org/x.whl", str(destino), "00" * 32,
                               urlopen=lambda *a, **k: _Resp(b"contenido de prueba"))
        finally:
            import shutil as _sh
            _sh.rmtree(tmp, ignore_errors=True)

    def test_metal_ausente_lanza_runtime_error_claro(self):
        tmp = Path(tempfile.mkdtemp(prefix="mlx-metal-"))
        try:
            sp = crear_entorno(tmp / "v")
            e = mlx._entorno(sp, cfg={})
            pypi_fn = lambda nombre: {"releases": {"0.32.5": [rueda("0.32.5")]}} if nombre == "mlx" else {"releases": {"0.32.5": []}}
            with self.assertRaises(RuntimeError) as ctx:
                mlx.preparar_etapa(e, "0.32.5", pypi_fn=pypi_fn, descargar=lambda *a, **k: None)
            self.assertIn("mlx-metal", str(ctx.exception))
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def test_procesos_con_mlx_mapea_lsof_a_pids(self):
        from unittest import mock
        import gestor_modelos.mlx_entornos as mlx_mod

        from gestor_modelos import tabla_procesos

        # La lectura de lsof pasó por el lector único `salida_ps` (bytes decodificados, con plazo):
        # el mock vive en ese seam, no en `subprocess`.
        salida = "p21781\nn/x/mlx/a.so\np623\nn/y/mlx_lm/b.so\n"
        fake_lsof = mock.Mock(return_value=salida)
        with mock.patch.object(mlx_mod, "salida_ps", fake_lsof):
            self.assertEqual(mlx_mod.procesos_con_mlx("/x/mlx"), [21781])
        fake_lsof.assert_called_once_with(
            [tabla_procesos.RUTA_LSOF, "-nP", "+D", "/x/mlx/mlx", "-Fpn"], timeout=180
        )


class AplicacionVerificada(unittest.TestCase):
    def _configurar(self, tmp, en_seco):
        from unittest import mock
        sp_tmp = tmp / "v"
        sp = crear_entorno(sp_tmp)
        stage = Path(str(sp) + "-stage")
        stage.mkdir()
        (stage / "mlx").mkdir()
        (stage / "mlx-0.32.5.dist-info").mkdir()
        (stage / "mlx_metal-0.32.5.dist-info").mkdir()
        prueba = {"ok": True, "apto": True, "estado": "apto", "razones": [],
                  "rondas": {"base": [{"ok": True, "causal_ms": 0.5, "packed_ms": 0.4}],
                              "nueva": [{"ok": True, "causal_ms": 0.5, "packed_ms": 0.4}]}}
        pypi_fn = lambda _nombre: {"releases": {"0.32.5": [rueda("0.32.5")]}}
        with mock.patch.object(mlx, "preparar_etapa", lambda *a, **k: stage), \
             mock.patch.object(mlx, "probar", lambda *a, **k: prueba), \
             mock.patch.object(mlx, "procesos_con_mlx", lambda *a, **k: []), \
             mock.patch.object(mlx, "_verificacion_posterior", lambda *a, **k: True):
            e = mlx._entorno(sp, cfg={})
            res = mlx.actualizar_entorno(e, ahora=AHORA, log=lambda m: None, en_seco=en_seco,
                                         pypi_fn=pypi_fn, estado_dir=tmp / "estado", cfg={})
        return sp, stage, res

    def test_apto_en_aplicacion_cambia_piezas_y_respalda_la_anterior(self):
        tmp = Path(tempfile.mkdtemp(prefix="mlx-apply-"))
        try:
            sp, stage, res = self._configurar(tmp, en_seco=False)
            self.assertEqual(res["estado"], "actualizada")
            self.assertTrue((sp / "mlx").is_dir())
            self.assertTrue((sp / "mlx-0.32.5.dist-info").is_dir())
            self.assertTrue((sp / ".mlx-anterior-0.32.4" / "mlx-0.32.4.dist-info").is_dir())
            self.assertFalse((sp / "mlx-0.32.4.dist-info").exists())
        finally:
            import shutil as _sh
            _sh.rmtree(tmp, ignore_errors=True)

    def test_apta_en_seco_no_cambia_nada(self):
        tmp = Path(tempfile.mkdtemp(prefix="mlx-apply-"))
        try:
            sp, stage, res = self._configurar(tmp, en_seco=True)
            self.assertEqual(res["estado"], "apta_en_seco")
            self.assertTrue((sp / "mlx-0.32.4.dist-info").is_dir())
            self.assertFalse((sp / "mlx-0.32.5.dist-info").exists())
            self.assertFalse((sp / "mlx").exists())
        finally:
            import shutil as _sh
            _sh.rmtree(tmp, ignore_errors=True)


class ProtegidosYFlags(unittest.TestCase):
    def test_entorno_protegido_no_se_actualiza_aunque_este_en_seco(self):
        from unittest import mock
        tmp = Path(tempfile.mkdtemp(prefix="mlx-prot-"))
        try:
            raiz = tmp / "runtimes" / "bloqueado" / ".venv"
            crear_entorno(raiz)
            raiz_real = str(raiz.resolve())
            cfg = {"entornos_protegidos": [raiz_real]}
            with mock.patch.object(mlx, "actualizar_entorno", side_effect=AssertionError("no debería llamarse")):
                estado = mlx.pasada(lambda m: None, estado_dir=tmp / "estado",
                                    ventana=lambda: (None, None), ahora=AHORA,
                                    raices=[tmp / "runtimes"], cfg=cfg, gh=lambda ruta: {})
            self.assertEqual(estado["estado"], "lista")
            self.assertEqual(estado["modo"], "en_seco")
            self.assertEqual([e["estado"] for e in estado["entornos"]], ["protegido"])
        finally:
            import shutil as _sh
            _sh.rmtree(tmp, ignore_errors=True)

    def test_aplicar_con_en_seco_es_error_2(self):
        self.assertEqual(mlx.main(["--aplicar", "--en-seco"]), 2)


if __name__ == "__main__":
    unittest.main()
