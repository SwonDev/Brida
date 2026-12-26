"""Recomendaciones de packs MTPLX con metadatos de HF y memoria sintéticos."""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import catalogo_magnitude, catalogo_motores, hf, lanzador_mtplx, licencias_modelos, memoria, novedades, procesos, recomendaciones
from gestor_modelos import rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores
from gestor_modelos.pruebas import casos_deteccion as banco

GIB = 1024**3
PREFIJO = "Youssofal/Qwen4-35B-A3B-MTPLX-"
DRAFTER = recomendaciones.DRAFTER_QWEN4_MTPLX
TAMANOS = {"Bare-Speed": 10, "Optimized-Speed": 12, "Optimized-Quality": 16}
BF16 = tuple(PREFIJO + variante for variante in TAMANOS)
FP16 = tuple(repo + "-FP16" for repo in BF16)
ARCHIVO_CATALOGO = Path(__file__).resolve().parents[2] / "bin" / "mcode-catalogo"


class TestRecomendacionesMtplxV3(unittest.TestCase):
    def setUp(self):
        self.perfil = {"chip": "Apple M5 Max", "ram_gib": 64, "techo_wired_gib": 52,
                       "techo_wired_actual_gib": 42, "wired_reposo_gib": 4, "ancho_banda_gbs": 300}
        self.disponible = 40
        self.listar = self.enterContext(mock.patch.object(hf, "listar", return_value=[]))
        self.detalle = self.enterContext(mock.patch.object(hf, "info_modelo", side_effect=self.info_sintetica))
        self.config = self.enterContext(mock.patch.object(hf, "completar_config", side_effect=lambda info, _: info))
        self.candidatos = self.enterContext(parches_motores.parchear(recomendaciones.motores, "candidatos",
                                                              side_effect=self.motores_sinteticos))
        self.instalable = self.enterContext(
            parches_motores.parchear(recomendaciones.motores, "instalable", return_value=False))
        self.eval_hf = self.enterContext(mock.patch.object(recomendaciones, "evaluaciones", return_value=None))
        self.ya = self.enterContext(mock.patch.object(recomendaciones, "instalados", return_value=set()))
        for modulo, atributo, valor in (
            (recomendaciones.hardware, "perfil", self.perfil),
            (recomendaciones.ajuste, "calibracion", {}),
            (recomendaciones.disco, "leer", None),
            (recomendaciones.origen_modelo, "lo_que_tengo", {}),
            (recomendaciones, "leer_radar_loras_cache", None),
            (recomendaciones.util, "guardar_json", None),
            (catalogo_magnitude, "listar", []),
            (catalogo_motores, "listar", []),
            (novedades, "leer_cache_motores", {}),
            (procesos, "presion_memoria", 1),
            (memoria, "margen_sistema_gib", 8.0),
        ):
            self.enterContext(parches_motores.parchear(modulo, atributo, return_value=valor))
        self.lectura = self.enterContext(mock.patch.object(
            procesos, "memoria_disponible", side_effect=lambda: {"disponible_gib": self.disponible}))
        self.wired = self.enterContext(mock.patch.object(procesos, "wired_gib", return_value=6.0))
        self.enterContext(mock.patch.object(recomendaciones.credenciales, "leer",
                                            side_effect=AssertionError("sin lectura de credenciales")))

    @staticmethod
    def motores_sinteticos(formato, tipo):
        if tipo != "chat":
            return []
        return {"mtplx": [("mtplx", {}, True)], "mlx": [("mlx", {}, True)]}.get(formato, [])

    @staticmethod
    def info_sintetica(repo, revision, token):
        if repo == DRAFTER:
            return {"repo": repo, "sha": "b" * 40, "gated": False,
                    "archivos": [{"ruta": "model.safetensors", "tam": GIB}]}
        mtplx = repo in BF16 + FP16
        variante = repo.removeprefix(PREFIJO).removesuffix("-FP16")
        return {
            "repo": repo, "sha": "a" * 40, "pipeline_tag": "text-generation", "tags": [] if mtplx else ["mlx"],
            "archivos": [{"ruta": "modelo.safetensors", "tam": TAMANOS.get(variante, 20) * GIB}]
            + ([{"ruta": "MTPLX_PACK_MANIFEST.json", "tam": 100}] if mtplx else []),
            "config": {"num_hidden_layers": 8, "hidden_size": 1024, "num_attention_heads": 8,
                       "num_key_value_heads": 2, "max_position_embeddings": 32768},
        }

    def calcular(self):
        return recomendaciones.calcular(token="")

    def test_seis_packs_con_precision_por_generacion(self):
        self.enterContext(mock.patch.dict(os.environ, {"LC_ALL": "es_ES.UTF-8"}, clear=True))
        for chip, repos, precision in (("Apple M1", FP16, "FP16"), ("Apple M2 Ultra", FP16, "FP16"),
                                      ("Apple M3 Pro", BF16, "BF16"), ("Apple M4", BF16, "BF16"),
                                      ("Apple M5 Max", BF16, "BF16")):
            with self.subTest(chip=chip):
                self.perfil["chip"] = chip
                self.detalle.reset_mock()
                resultado = self.calcular()
                filas = resultado["candidatos"]
                self.assertEqual(self.detalle.call_args_list,
                                 [mock.call(DRAFTER, None, ""), *[mock.call(repo, None, "") for repo in repos]])
                self.assertCountEqual([c["repo"] for c in filas], repos)
                self.assertEqual({(c["cuantizacion"], c["motor"], c["formato"]) for c in filas},
                                 {(precision, "mtplx", "mtplx")})
                self.assertTrue(all("Pack oficial de Qwen4 35B-A3B para MTPLX" in c["motivo"] for c in filas))
                self.assertEqual({c["tope_memoria_mtplx_gib"] for c in filas}, {20.0, 22.0, 26.0})

    def test_descripcion_mtplx_usa_el_idioma_del_backend_y_reserva_espanol(self):
        with mock.patch.dict(os.environ, {"LC_ALL": "en_US.UTF-8"}, clear=True):
            motivo_en = next(c["motivo"] for c in self.calcular()["candidatos"] if c["repo"] == BF16[0])
        self.assertIn("Official Qwen4 35B-A3B pack", motivo_en)
        with mock.patch.dict(os.environ, {"LC_ALL": "fr_FR.UTF-8"}, clear=True):
            motivo_reserva = next(c["motivo"] for c in self.calcular()["candidatos"] if c["repo"] == BF16[0])
        self.assertIn("Pack oficial de Qwen4 35B-A3B para MTPLX", motivo_reserva)

    def test_escaneo_catalogo_conserva_bf16_y_fp16_de_la_misma_variante(self):
        if not rutas.PRUEBA:
            self.fail("El catálogo MTPLX solo se prueba con las rutas aisladas de GESTOR_PRUEBA")
        os.makedirs(rutas.PRUEBA, mode=0o700, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="mtplx-catalogo-", dir=rutas.PRUEBA) as temporal:
            raiz = Path(temporal) / "models"
            raiz.mkdir()
            binario = Path(temporal) / "mtplx"
            binario.write_text("simulado", encoding="utf-8")
            nombres = (
                "qwen4-35b-a3b-mtplx-bare-speed",
                "qwen4-35b-a3b-mtplx-optimized-speed",
                "qwen4-35b-a3b-mtplx-optimized-quality",
                "qwen4-35b-a3b-mtplx-bare-speed-fp16",
                "qwen4-35b-a3b-mtplx-optimized-speed-fp16",
                "qwen4-35b-a3b-mtplx-optimized-quality-fp16",
            )
            for nombre in nombres:
                pack = raiz / nombre
                pack.mkdir()
                (pack / "MTPLX_PACK_MANIFEST.json").write_text("{}", encoding="utf-8")
                (pack / "mtplx_runtime.json").write_text("{}", encoding="utf-8")
                (pack / "model.safetensors").write_bytes(banco.safetensors())
                (pack / "config.json").write_text(
                    json.dumps({"num_hidden_layers": 8, "num_key_value_heads": 2}), encoding="utf-8")

            spec = importlib.util.spec_from_loader(
                "mcode_catalogo_mtplx_prueba", importlib.machinery.SourceFileLoader(
                    "mcode_catalogo_mtplx_prueba", str(ARCHIVO_CATALOGO)))
            self.assertIsNotNone(spec)
            modulo = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(modulo)
            with parches_motores.parchear(modulo, "MODELOS", str(raiz)), \
                    parches_motores.parchear(modulo, "binario_mtplx", return_value=str(binario)), \
                    parches_motores.parchear(modulo, "no_responde", return_value=False):
                catalogo = {}
                modulo.anadir_entradas_mtplx(catalogo)

            self.assertEqual(len(catalogo), 6)
            self.assertIn("qwen4-35b-a3b-bare-speed", catalogo)
            self.assertIn("qwen4-35b-a3b-bare-speed-fp16", catalogo)
            self.assertEqual(set(catalogo), set(modulo.IDS_MTPLX.values()))

    @staticmethod
    def _catalogo_mtplx(nombre: str = "mcode_catalogo_mtplx_prueba"):
        spec = importlib.util.spec_from_loader(
            nombre, importlib.machinery.SourceFileLoader(nombre, str(ARCHIVO_CATALOGO)))
        modulo = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(modulo)
        return modulo

    def test_identificador_mtplx_no_se_suplanta_por_subcadena(self):
        modulo = self._catalogo_mtplx("mcode_catalogo_suplantacion_prueba")
        oficiales = set(modulo.IDS_MTPLX.values())
        for slug, ident in modulo.IDS_MTPLX.items():
            self.assertEqual(modulo.identificador_mtplx(slug), ident)
            self.assertEqual(modulo.identificador_mtplx(modulo.PREFIJO_ORG_MTPLX + slug), ident)
            self.assertEqual(modulo.identificador_mtplx((modulo.PREFIJO_ORG_MTPLX + slug).upper()), ident)
        suplantaciones = (
            "x-qwen4-35b-a3b-mtplx-optimized-speed-y",
            "no-real-qwen4-35b-a3b-mtplx-bare-speed",
            "qwen4-35b-a3b-mtplx-bare-speed-extra",
            "models--otraorg--qwen4-35b-a3b-mtplx-optimized-quality-fp16",
            "qwen4-35b-a3b-mtplx",
        )
        for nombre in suplantaciones:
            self.assertIsNone(modulo.identificador_mtplx(nombre), nombre)
        if not rutas.PRUEBA:
            self.fail("El catálogo MTPLX solo se prueba con las rutas aisladas de GESTOR_PRUEBA")
        with tempfile.TemporaryDirectory(prefix="mtplx-suplantacion-", dir=rutas.PRUEBA) as temporal:
            for nombre in suplantaciones:
                carpeta = os.path.join(temporal, nombre)
                os.makedirs(carpeta)
                ident, _ = modulo.entrada_mtplx(nombre, {
                    "ruta": carpeta, "runtime": {}, "config": {}, "binario": "/bin/mtplx",
                })
                self.assertNotIn(ident, oficiales, nombre)

    def test_colisiones_de_identificador_mtplx_no_pisan_ni_dependen_del_disco(self):
        modulo = self._catalogo_mtplx("mcode_catalogo_colisiones_prueba")
        ident = "qwen4-35b-a3b-bare-speed"
        carpeta_a = "/pf/modelo-bbb"
        carpeta_b = "/pf/modelo-ccc"

        def construir(orden):
            catalogo = {ident: {"motor": "llamacpp"}}
            errores = io.StringIO()
            with parches_motores.parchear(modulo, "escanear_mtplx", return_value=orden), \
                    parches_motores.parchear(modulo, "entrada_mtplx",
                                      side_effect=lambda carpeta, datos: (ident, {"motor": "mtplx"})), \
                    contextlib.redirect_stderr(errores):
                modulo.anadir_entradas_mtplx(catalogo)
            return catalogo, errores.getvalue()

        # Dos carpetas MTPLX que dan el mismo identificador, en órdenes de disco opuestos.
        primer, avisos_primero = construir({carpeta_a: {}, carpeta_b: {}})
        segundo, avisos_segundo = construir({carpeta_b: {}, carpeta_a: {}})

        # `sorted` fija el orden de carpetas. El identificador lo ocupa otro motor, así que la
        # primera carpeta MTPLX recibe `-2` y la segunda `-3`; el resultado no cambia con el disco.
        self.assertEqual(primer, segundo)
        self.assertEqual(avisos_primero, avisos_segundo)
        self.assertEqual(primer[ident]["motor"], "llamacpp")
        self.assertEqual(primer[f"{ident}-2"]["motor"], "mtplx")
        self.assertEqual(primer[f"{ident}-3"]["motor"], "mtplx")
        self.assertEqual(len(primer), 3)
        self.assertIn(f"«{ident}» ya existe", avisos_primero)
        self.assertIn("modelo-bbb", avisos_primero)
        self.assertIn(f"«{ident}-2»", avisos_primero)
        self.assertIn("modelo-ccc", avisos_primero)
        self.assertIn(f"«{ident}-3»", avisos_primero)

    def test_entrada_mtplx_conserva_limites_fijos_ante_ajustes(self):
        if not rutas.PRUEBA:
            self.fail("El catálogo MTPLX solo se prueba con las rutas aisladas de GESTOR_PRUEBA")
        os.makedirs(rutas.PRUEBA, mode=0o700, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="mtplx-entorno-", dir=rutas.PRUEBA) as temporal:
            spec = importlib.util.spec_from_loader(
                "mcode_catalogo_limites_prueba", importlib.machinery.SourceFileLoader(
                    "mcode_catalogo_limites_prueba", str(ARCHIVO_CATALOGO)))
            self.assertIsNotNone(spec)
            modulo = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(modulo)
            ident = "qwen4-35b-a3b-optimized-speed"
            peso = Path(temporal) / "model.safetensors"
            peso.touch()
            peso.stat()
            with peso.open("r+b") as archivo:
                archivo.truncate(12 * GIB)
            ajustes = {"contexto": 32768, "kv": "q8", "entorno": {
                "MTPLX_MEMORY_LIMIT_BYTES": "99G",
                "MTPLX_WIRED_LIMIT_BYTES": "98G",
                "MTPLX_MLX_CACHE_LIMIT": "97G",
                "MTPLX_SESSION_BANK_MAX_BYTES": "96G",
            }}
            with mock.patch.object(modulo.hardware_gestor, "_ram_gib", return_value=128.0), \
                    mock.patch.dict(modulo.AJUSTES_MTPLX, {ident: ajustes}):
                _, entrada = modulo.entrada_mtplx("qwen4-35b-a3b-mtplx-optimized-speed", {
                    "ruta": temporal, "runtime": {}, "config": {}, "binario": "/bin/mtplx",
                })

        minimo = str(12 * GIB + 6 * GIB + 16 * GIB)
        self.assertEqual(entrada["entorno"]["MTPLX_MEMORY_LIMIT_BYTES"], minimo)
        self.assertEqual(entrada["entorno"]["MTPLX_WIRED_LIMIT_BYTES"], minimo)
        self.assertEqual(entrada["entorno"]["MTPLX_MLX_CACHE_LIMIT"], "1G")
        self.assertEqual(entrada["entorno"]["MTPLX_SESSION_BANK_MAX_BYTES"], "1536M")

    def test_packs_no_qwen4_conservan_limites_de_entorno_mtplx(self):
        if not rutas.PRUEBA:
            self.fail("El catálogo MTPLX solo se prueba con las rutas aisladas de GESTOR_PRUEBA")
        with tempfile.TemporaryDirectory(prefix="mtplx-otro-pack-", dir=rutas.PRUEBA) as temporal:
            peso = Path(temporal) / "model.safetensors"
            peso.touch()
            with peso.open("r+b") as archivo:
                archivo.truncate(2 * GIB)
            spec = importlib.util.spec_from_loader(
                "mcode_catalogo_otro_pack_prueba", importlib.machinery.SourceFileLoader(
                    "mcode_catalogo_otro_pack_prueba", str(ARCHIVO_CATALOGO)))
            modulo = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(modulo)
            _, entrada = modulo.entrada_mtplx("otro-pack-mtplx", {
                "ruta": temporal, "runtime": {}, "config": {}, "binario": "/bin/mtplx",
            })
        self.assertEqual(entrada["entorno"]["MTPLX_MEMORY_LIMIT_BYTES"], "14G")
        self.assertEqual(entrada["entorno"]["MTPLX_WIRED_LIMIT_BYTES"], "13G")

    def test_plan_memoria_mtplx_usa_pesos_y_funciones_de_la_version_300(self):
        pesos = lanzador_mtplx.bytes_pesos_residentes_qwen4([
            {"ruta": "model-00001-of-00002.safetensors", "tam": 7 * GIB},
            {"ruta": "model-00002-of-00002.safetensors", "tam": 5 * GIB},
            {"ruta": "mtp.safetensors", "tam": 2 * GIB},
            {"ruta": "vision.safetensors", "tam": 30 * GIB},
            {"ruta": "config.json", "tam": 100},
        ])
        self.assertEqual(pesos, 14 * GIB)
        plan_64 = lanzador_mtplx.plan_memoria_qwen4(pesos, 64 * GIB)
        self.assertEqual(plan_64["margen_residente_bytes"], 2 * GIB)
        self.assertEqual(plan_64["reserva_sistema_bytes"], 8 * GIB)
        self.assertEqual(plan_64["tope_bytes"], 24 * GIB)
        plan_128 = lanzador_mtplx.plan_memoria_qwen4(pesos, 128 * GIB)
        self.assertEqual(plan_128["margen_residente_bytes"], 6 * GIB)
        self.assertEqual(plan_128["reserva_sistema_bytes"], 16 * GIB)
        self.assertEqual(plan_128["tope_bytes"], 36 * GIB)
        self.assertIsNone(lanzador_mtplx.plan_memoria_qwen4(True, 128 * GIB))
        self.assertIsNone(lanzador_mtplx.bytes_pesos_residentes_qwen4([("model.safetensors", 0)]))

    def test_memoria_disponible_decide_que_variantes_caben(self):
        self.disponible = 33
        with mock.patch.dict(os.environ, {"LC_ALL": "es_ES.UTF-8"}, clear=True):
            resultado = self.calcular()
            self.assertCountEqual([c["repo"] for c in resultado["candidatos"]], BF16[:2])
            self.assertIn("mínimo del pack MTPLX", resultado["descartes"][BF16[2]])
            for candidato in resultado["candidatos"]:
                self.assertTrue(candidato["a_32k"]["cabe"])
                self.assertAlmostEqual(
                    candidato["a_32k"]["margen_gib"] + candidato["a_32k"]["memoria_gib"],
                    candidato["tope_memoria_mtplx_gib"] + candidato["memoria_drafter_gib"], places=1)
            self.disponible = 20
            self.assertEqual(self.calcular()["candidatos"], [])

    def test_minimo_mtplx_no_recomendado_si_supera_el_presupuesto_fisico(self):
        self.perfil["ram_gib"] = 32
        with mock.patch.dict(os.environ, {"LC_ALL": "es_ES.UTF-8"}, clear=True):
            resultado = self.calcular()
        self.assertCountEqual([c["repo"] for c in resultado["candidatos"]], BF16[:2])
        self.assertIn("supera el presupuesto del Mac", resultado["descartes"][BF16[2]])
        self.assertIn("mínimo del pack MTPLX", resultado["descartes"][BF16[2]])

    def test_el_wired_actual_puede_limitar_un_pack_aunque_haya_memoria_reutilizable(self):
        self.wired.return_value = 31.0
        self.assertEqual([c["repo"] for c in self.calcular()["candidatos"]], [BF16[0]])
        self.wired.return_value = 43.0
        self.assertEqual(self.calcular()["candidatos"], [])

    def test_sin_lectura_de_memoria_o_chip_admitido_tampoco_entran_por_tendencias(self):
        self.listar.return_value = [{"repo": repo} for repo in BF16 + FP16]
        for chip, disponible, wired in (("Apple M5", None, 6), ("Apple M5", 40, None), ("Apple M10", 40, 6),
                                       ("Intel Core i9", 40, 6), (None, 40, 6)):
            with self.subTest(chip=chip, disponible=disponible, wired=wired):
                self.perfil["chip"], self.disponible = chip, disponible
                self.wired.return_value = wired
                self.assertEqual(self.calcular()["evaluados"], 0)
        self.detalle.assert_not_called()

    def test_motor_instalable_sin_instalar_y_motor_inaccesible(self):
        self.candidatos.side_effect = None
        self.candidatos.return_value = [("mtplx", {}, False)]
        self.listar.return_value = [{"repo": repo} for repo in BF16 + FP16]
        resultado = self.calcular()
        self.assertEqual(resultado["evaluados"], 0)
        self.assertEqual(resultado["descartes"], {
            repo: "ningún motor MTPLX instalado o instalable" for repo in BF16
        })
        self.detalle.assert_not_called()
        self.lectura.assert_not_called()
        self.instalable.assert_called_once_with("mtplx")
        self.instalable.return_value = True
        self.assertCountEqual([c["repo"] for c in self.calcular()["candidatos"]], BF16)
        self.candidatos.return_value = [("otro", {}, True)]
        self.assertEqual(self.calcular()["evaluados"], 0)

    def test_presupuesto_compartido_deduplicacion_y_modelo_ya_instalado(self):
        self.ya.return_value = {BF16[2].lower()}
        genericos = [f"autor/modelo-{i}" for i in range(32)]
        self.listar.return_value = (
            [{"repo": BF16[0].lower(), "tendencia": 37}, {"repo": FP16[0]}, {"repo": BF16[2]}]
            + [{"repo": repo} for repo in genericos]
        )
        resultado = self.calcular()
        limite = recomendaciones.MAX_EVALUADOS
        self.assertEqual(len(self.listar.call_args_list), 8)
        self.assertEqual(resultado["evaluados"], limite)
        esperados = [*BF16[:2], *genericos[:limite - 2]]
        self.assertEqual(self.detalle.call_args_list,
                         [mock.call(DRAFTER, None, ""), *[mock.call(repo, None, "") for repo in esperados]])
        self.assertEqual(self.config.call_count, limite)
        self.assertEqual(self.eval_hf.call_count, recomendaciones.MAX_CANDIDATOS)
        fila = next(c for c in resultado["candidatos"] if c["repo"] == BF16[0])
        self.assertEqual(fila["tendencia_hf"]["trending_score"], 37)

    def test_el_que_no_cabe_lleva_sus_cifras_aparte_del_texto(self):
        def detalle(repo, revision, token):
            info = self.info_sintetica(repo, revision, token)
            if repo == "autor/enorme":
                info["archivos"] = [{**a, "tam": 900 * 1024 ** 3} if a["ruta"].endswith(".safetensors") else a
                                    for a in info["archivos"]]
            return info

        self.detalle.side_effect = detalle
        self.listar.return_value = [{"repo": "autor/enorme"}]
        resultado = self.calcular()
        self.assertTrue(resultado["descartes"]["autor/enorme"].startswith("no cabe ni con"), resultado["descartes"])
        falta = resultado["descartes_memoria"]["autor/enorme"]
        self.assertEqual(set(falta), {"contexto", "necesita_gib", "tope_gib"})
        self.assertGreater(falta["necesita_gib"], 900)
        self.assertEqual(set(resultado["descartes_memoria"]), {"autor/enorme"}, "solo los que no caben")

    def test_exige_formato_mtplx_acceso_publico_y_tamano_de_todos_los_pesos(self):
        def detalle(repo, revision, token):
            info = self.info_sintetica(repo, revision, token)
            if repo == BF16[0]:
                info["archivos"].pop()
                info["tags"] = ["mlx"]
            elif repo == BF16[1]:
                info["gated"] = "manual"
            elif repo == BF16[2]:
                info["archivos"].append({"ruta": "otra-parte.safetensors", "tam": 0})
            return info

        self.detalle.side_effect = detalle
        resultado = self.calcular()
        self.assertEqual(resultado["candidatos"], [])
        self.assertIn("ya no se reconoce", resultado["descartes"][BF16[0]])
        self.assertIn("requiere acceso", resultado["descartes"][BF16[1]])
        self.assertIn("tamaño de los pesos", resultado["descartes"][BF16[2]])

    def test_sin_configuracion_para_calcular_kv_no_estima_el_ajuste(self):
        self.config.side_effect = lambda info, _: {**info, "config": {}}
        resultado = self.calcular()
        self.assertEqual(resultado["candidatos"], [])
        self.assertCountEqual(resultado["descartes"], BF16)
        for motivo in resultado["descartes"].values():
            self.assertIn("no se puede calcular el KV", motivo)

    def test_drafter_se_cuenta_en_memoria_y_falla_cerrado_sin_tamano(self):
        self.disponible = 33
        candidato = self.calcular()["candidatos"][0]
        self.assertAlmostEqual(candidato["memoria_drafter_gib"], 1.0, places=2)
        self.assertIn("DFlash2: 1 GB reservados", candidato["motivo"])

        self.detalle.side_effect = lambda repo, revision, token: (
            {"repo": repo, "gated": False, "archivos": []} if repo == DRAFTER
            else self.info_sintetica(repo, revision, token)
        )
        resultado = self.calcular()
        self.assertEqual(resultado["candidatos"], [])
        self.assertIn("DFlash2", resultado["descartes"][BF16[0]])

    def test_el_candidato_avisa_de_la_region_incierta_sin_descartarlo(self):
        h3 = "minimax-h3-community-license-agreement"

        def detalle(repo, revision, token):
            info = self.info_sintetica(repo, revision, token)
            if repo == BF16[0]:
                info["licencia"] = h3
            return info

        self.detalle.side_effect = detalle
        with mock.patch.dict(os.environ, {"LC_ALL": "es_ES.UTF-8", "BRIDA_IDIOMA_ORDEN": "es"}, clear=True):
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
                incierto = self.calcular()["candidatos"]
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value="MX"):
                permitido = self.calcular()["candidatos"]
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value="ES"):
                excluido = self.calcular()
        fila = next(c for c in incierto if c["repo"] == BF16[0])
        self.assertIn("MiniMax H3 Community License Agreement", fila["aviso_licencia"])
        self.assertIn("leer la región de este Mac", fila["aviso_licencia"])
        self.assertNotIn("aviso_licencia", next(c for c in incierto if c["repo"] == BF16[1]))
        self.assertNotIn("aviso_licencia", next(c for c in permitido if c["repo"] == BF16[0]))
        self.assertNotIn(BF16[0], [c["repo"] for c in excluido["candidatos"]])
        self.assertIn("MiniMax H3 Community License Agreement", excluido["descartes"][BF16[0]])

    def test_no_consulta_drafter_si_falta_memoria_actual(self):
        self.disponible = None
        self.assertEqual(self.calcular()["candidatos"], [])
        self.detalle.assert_not_called()
