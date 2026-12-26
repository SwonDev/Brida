"""Extracción y normalización de metadatos por modelo: pruebas unitarias.

Fixtures reales (API de HF y config.json) — solo lectura, sin red.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import fabricantes, modelo_metadatos

FIXTURES = os.path.join(os.path.dirname(__file__), "fixtures")


class TestExtraerConfig(unittest.TestCase):
    def test_qwen35_real_fixture(self):
        with open(os.path.join(FIXTURES, "qwen3.5-0.8b.json"), encoding="utf-8") as f:
            config = json.load(f)
        extra = modelo_metadatos.extraer_config(config)
        self.assertEqual(extra.get("moe"), False)
        self.assertEqual(extra.get("contexto"), 262144)
        self.assertEqual(extra.get("parametros_totales"), 644349952)

    def test_sin_config_no_inventa(self):
        # Sin entrada no se finge nada ({}). Con entrada vacía, las facetas booleanas
        # y numéricas conservan None (el contrato de la app); extraer_config no tiene
        # facetas de texto.
        self.assertEqual(modelo_metadatos.extraer_config(None), {})
        extra = modelo_metadatos.extraer_config({})
        self.assertTrue(extra, "las claves conocidas siguen publicadas")
        self.assertTrue(all(v is None for v in extra.values()), extra)


class TestExtraerFicha(unittest.TestCase):
    def test_qwen35_08b_real_fixture(self):
        with open(os.path.join(FIXTURES, "hf_qwen35_08b.json"), encoding="utf-8") as f:
            info = json.load(f)
        extra = modelo_metadatos.extraer_ficha(info)
        self.assertEqual(extra.get("fabricante"), "qwen")
        self.assertEqual(extra.get("formato"), "safetensors")
        self.assertEqual(extra.get("modalidad"), "vision")
        self.assertEqual(extra.get("licencia"), "apache-2.0")
        self.assertEqual(extra.get("parametros_totales"), 873438784)
        # safetensors_total es PARÁMETROS (867 000 000), nunca bytes. El tamaño se
        # deriva de la suma de archivos (1.648 GiB), no de parámetros.
        self.assertAlmostEqual(extra.get("tamano_gib"), 1.648, places=2)
        # La faceta numérica de contexto conserva None (no «sin dato»).
        self.assertEqual(extra.get("contexto"), None)

    def test_qwen35_4bit_mlx_real_fixture(self):
        with open(os.path.join(FIXTURES, "hf_mlx_qwen35_4bit.json"), encoding="utf-8") as f:
            info = json.load(f)
        extra = modelo_metadatos.extraer_ficha(info)
        self.assertEqual(extra.get("fabricante"), "qwen")
        self.assertEqual(extra.get("formato"), "mlx")
        self.assertEqual(extra.get("cuantizacion"), "4bit")
        self.assertEqual(extra.get("licencia"), "apache-2.0")
        self.assertEqual(extra.get("parametros_totales"), 852985920)

    def test_sin_info_no_inventa(self):
        # Sin entrada → {} (nada); con entrada vacía, las booleanas y numéricas conservan
        # None (contrato de la app); solo las facetas de texto publican «sin dato».
        self.assertEqual(modelo_metadatos.extraer_ficha(None), {})
        extra = modelo_metadatos.extraer_ficha({})
        self.assertTrue(extra, "las claves conocidas siguen publicadas")
        self.assertNotEqual(extra.get("formato"), None, "el formato desconocido es honesto, no None")
        self.assertNotEqual(extra.get("modalidad"), None, "la modalidad nunca queda en None")
        self.assertTrue(all(v in ("sin dato", "desconocido", "chat", "otro", None) for v in extra.values()), extra)

    def test_ficha_publica_sin_dato_por_faceta_desconocida(self):
        # Las facetas de texto desconocidas publican «sin dato»; las booleanas y
        # numéricas conservan None (el contrato de la app).
        with open(os.path.join(FIXTURES, "hf_qwen35_08b.json"), encoding="utf-8") as f:
            info = json.load(f)
        info.pop("licencia", None)
        info.pop("cardData", None)
        info["tags"] = [t for t in (info.get("tags") or []) if not t.startswith("license:")]
        info.pop("config", None)
        info["safetensors_total"] = None
        extra = modelo_metadatos.extraer_ficha(info)
        self.assertEqual(extra.get("licencia"), "sin dato")
        self.assertIsNone(extra.get("contexto"))
        self.assertIsNone(extra.get("moe"))
        self.assertNotEqual(extra.get("fabricante"), "sin dato")


class TestExtraerGguf(unittest.TestCase):
    def test_cabecera_sintetica(self):
        ruta = os.path.join(FIXTURES, "cabecera-sintetica.gguf.bin")
        with open(ruta, "rb") as f:
            datos = f.read()
        from gestor_modelos import gguf_cabecera

        metadatos = gguf_cabecera.analizar(datos)
        self.assertEqual(metadatos.get("estado"), "verificada")
        self.assertEqual(metadatos.get("version"), 3)
        extra = modelo_metadatos.extraer_gguf(metadatos)
        self.assertEqual(extra.get("formato"), "gguf")
        self.assertEqual(extra.get("cuantizacion"), "q8_0")
        self.assertEqual(extra.get("contexto"), 32768)
        self.assertEqual(extra.get("nombre"), "sintetico-q8_0")
        self.assertEqual(extra.get("arquitectura"), "demo")

    def test_sin_metadatos_no_inventa(self):
        # Sin entrada o no verificada → {} (nada); con entrada verificada, las facetas
        # desconocidas se publican como «sin dato».
        self.assertEqual(modelo_metadatos.extraer_gguf(None), {})
        self.assertEqual(modelo_metadatos.extraer_gguf({"estado": "ilegible"}), {})

    def test_gguf_publica_sin_dato_por_faceta_desconocida(self):
        # Formato y nombre/arquitectura/cuantizacion se publican «sin dato»; el contexto numérico
        # conserva None (nunca «sin dato»; el contrato de la app ni lo decodifica).
        metadatos = {"estado": "verificada"}
        extra = modelo_metadatos.extraer_gguf(metadatos)
        self.assertEqual(extra.get("formato"), "gguf")
        self.assertEqual(extra.get("cuantizacion"), "sin dato")
        self.assertIsNone(extra.get("contexto"))
        self.assertEqual(extra.get("nombre"), "sin dato")
        self.assertEqual(extra.get("arquitectura"), "sin dato")


class TestExtraerRecomendado(unittest.TestCase):
    def test_recomendado_con_techo_calcula_cabe(self):
        cand = {
            "repo": "Qwen/Qwen3.5-0.8B-MLX",
            "formato": "mlx",
            "vision": False,
            "motor": "mlx-serve",
            "cuantizacion": None,
            "contexto": 131072,
            "memoria_gib": 9.3,
            "licencia": "mit",
            "parametros": 7893392800,
        }
        extra = modelo_metadatos.extraer_recomendado(cand, techo_gib=30.0)
        self.assertEqual(extra.get("fabricante"), "qwen")
        self.assertEqual(extra.get("formato"), "mlx")
        self.assertEqual(extra.get("cabe"), True)
        self.assertEqual(extra.get("licencia"), "mit")
        self.assertEqual(extra.get("parametros_totales"), 7893392800)

    def test_recomendado_sin_techo_sin_contexto_no_finge_cabe(self):
        # Sin el contexto del recomendado — sin medición — el «cabe» no se afirma.
        cand = {"repo": "Qwen/X", "formato": "mlx", "memoria_gib": 9.3}
        extra = modelo_metadatos.extraer_recomendado(cand, None)
        self.assertIsNone(extra.get("cabe"))

    def test_recomendado_con_contexto_medido_es_cabe_medido(self):
        # El candidato solo existe si cabe en el contexto elegido — la medición viaja explícita
        # («cabe» + contexto), nunca un 32K fijo.
        cand = {"repo": "Qwen/X", "formato": "mlx", "memoria_gib": 9.3, "contexto": 131072,
                "cabe": True}
        extra = modelo_metadatos.extraer_recomendado(cand, None)
        self.assertEqual(extra.get("cabe"), True)
        self.assertEqual(extra.get("cabe_fuente"), "medido")

    def test_recomendado_sin_medida_no_finge_cabe_medido(self):
        # Con contexto pero sin «cabe» explícito ni medición 32K, no se afirma «medido».
        cand = {"repo": "Qwen/X", "formato": "mlx", "memoria_gib": 9.3, "contexto": 131072}
        extra = modelo_metadatos.extraer_recomendado(cand, None)
        self.assertIsNone(extra.get("cabe"))
        self.assertEqual(extra.get("cabe_fuente"), "sin dato")

    def test_recomendado_32k_cabe_es_medido(self):
        # La medición 32K del candidato es «cabe medido» (no un 32K inventado).
        cand = {"repo": "Qwen/X", "formato": "mlx", "memoria_gib": 9.3, "contexto": 131072,
                "a_32k": {"contexto": 32768, "memoria_gib": 8.0, "cabe": True}}
        extra = modelo_metadatos.extraer_recomendado(cand, None)
        self.assertEqual(extra.get("cabe"), True)
        self.assertEqual(extra.get("cabe_fuente"), "medido")


class TestSinDatoEnLosOtrosExtractores(unittest.TestCase):
    """Las facetas de texto desconocidas publican «sin dato»; las booleanas y
    numéricas conservan None (el contrato de la app espera null en esos campos)."""

    def test_recomendado_publica_sin_dato_en_facetas_desconocidas(self):
        cand = {"repo": "Qwen/X", "formato": "mlx", "memoria_gib": 9.3}
        extra = modelo_metadatos.extraer_recomendado(cand, None)
        self.assertEqual(extra.get("fabricante"), "qwen")
        self.assertEqual(extra.get("formato"), "mlx")
        self.assertEqual(extra.get("cuantizacion"), "sin dato")
        self.assertIsNone(extra.get("moe"))
        self.assertIsNone(extra.get("parametros_totales"))
        self.assertIsNone(extra.get("parametros_activos"))
        self.assertEqual(extra.get("motor"), "sin dato")
        self.assertEqual(extra.get("licencia"), "sin dato")
        self.assertIsNone(extra.get("contexto"))

    def test_civitai_publica_sin_dato_en_facetas_desconocidas(self):
        extra = modelo_metadatos.extraer_civitai({"tipo": "checkpoint"})
        self.assertEqual(extra.get("creador"), "sin dato")
        self.assertEqual(extra.get("fabricante"), "sin dato")
        self.assertEqual(extra.get("formato"), "sin dato")
        self.assertIsNone(extra.get("tamano_gib"))
        self.assertEqual(extra.get("licencia"), "sin dato")
        self.assertEqual(extra.get("modalidad"), "imagen")


class TestExtraerInventario(unittest.TestCase):
    def test_catalogo_omlx_vision(self):
        spec = {
            "motor": "omlx",
            "contexto": 262144,
            "vision": True,
            "origen": "override",
            "pesos_gib": 87.0,
            "formato": "mlx",
        }
        extra = modelo_metadatos.extraer_inventario(spec)
        self.assertEqual(extra.get("formato"), "mlx")
        self.assertEqual(extra.get("modalidad"), "vision")
        self.assertEqual(extra.get("tamano_gib"), 87.0)
        self.assertEqual(extra.get("contexto"), 262144)
        self.assertEqual(extra.get("motor"), "omlx")

    def test_sin_pesos_ni_perfil_no_finge_cabe(self):
        spec = {"motor": "llamacpp", "contexto": 131072, "vision": False, "pesos_gib": 12.5}
        extra = modelo_metadatos.extraer_inventario(spec)
        self.assertIsNone(extra.get("cabe"))


class TestArchivosDelModeloSoloLectura(unittest.TestCase):
    """La carpeta de un modelo es de solo lectura: leer su config.json, su tokenizador o la cabecera de sus pesos
    no cambia ni su contenido, ni su tamaño, ni su fecha, ni crea archivos nuevos dentro (Osaurus #2633)."""

    def _huella(self, carpeta: str) -> dict:
        filas = {}
        for actual, dirs, ficheros in os.walk(carpeta):
            dirs.sort()
            for nombre in sorted(dirs + ficheros):
                ruta = os.path.join(actual, nombre)
                rel = os.path.relpath(ruta, carpeta)
                if os.path.islink(ruta):
                    filas[rel] = ("l", os.readlink(ruta))
                elif os.path.isdir(ruta):
                    filas[rel] = ("d", None)
                else:
                    st = os.stat(ruta)
                    with open(ruta, "rb") as fh:
                        filas[rel] = ("f", st.st_size, st.st_mtime_ns, hashlib.sha256(fh.read()).hexdigest())
        return filas

    def test_leer_un_modelo_no_cambia_ni_crea_nada_en_su_carpeta(self):
        base = tempfile.mkdtemp(prefix="modelo-solo-lectura-")
        self.addCleanup(self._borrar, base)
        carpeta = os.path.join(base, "modelo")
        os.makedirs(carpeta)
        config = {
            "architectures": ["Qwen3ForCausalLM"],
            "hidden_size": 4096,
            "num_hidden_layers": 32,
            "num_attention_heads": 32,
            "num_key_value_heads": 8,
            "vocab_size": 151936,
            "max_position_embeddings": 131072,
            "torch_dtype": "bfloat16",
        }
        archivos = {
            "config.json": json.dumps(config, ensure_ascii=False, indent=2).encode("utf-8"),
            "tokenizer.json": json.dumps({"version": "1.0", "model": {"type": "BPE"}}).encode("utf-8"),
            "pesos.safetensors": b"\x00" * 64 + b"pesos-de-prueba-sinteticos",
        }
        for nombre, contenido in archivos.items():
            with open(os.path.join(carpeta, nombre), "wb") as fh:
                fh.write(contenido)
            os.chmod(os.path.join(carpeta, nombre), 0o444)
        os.chmod(carpeta, 0o555)
        antes = self._huella(base)
        spec = {
            "motor": "mlx",
            "motor_elegido": "mlx",
            "pesos": os.path.join(carpeta, "pesos.safetensors"),
            "pesos_gib": 0.5,
            "contexto": 131072,
        }
        extra = modelo_metadatos.extraer_inventario(spec, perfil={"memoria_gib": 64.0, "kv_gib_por_token": 0.0001})
        self.assertEqual(extra.get("contexto"), 131072)
        self.assertIsNotNone(extra.get("moe"), "la ficha se calculó leyendo el config.json del modelo")
        self.assertTrue(modelo_metadatos.extraer_config(config).get("contexto"))
        self.assertEqual(self._huella(base), antes,
                         "leer los metadatos del modelo cambió su carpeta o creó archivos dentro")

    def _borrar(self, base: str) -> None:
        for actual, dirs, _ in os.walk(base):
            for nombre in dirs:
                try:
                    os.chmod(os.path.join(actual, nombre), 0o755)
                except OSError:
                    pass
        shutil.rmtree(base, ignore_errors=True)


class TestNormalizar(unittest.TestCase):
    def test_orden_de_prioridad(self):
        norma = modelo_metadatos.normalizar(
            {"formato": "gguf", "fabricante": "meta", "contexto": 131072},
            {"formato": "mlx", "contexto": 262144},
        )
        self.assertEqual(norma["formato"], "gguf")
        self.assertEqual(norma["fabricante"], "meta")
        self.assertEqual(norma["contexto"], 131072)

    def test_cabe_explicito_manda(self):
        norma = modelo_metadatos.normalizar(
            {"cabe": False},
            cabe=True,
        )
        self.assertIs(norma["cabe"], True)

    def test_fuentes_vacias_no_pisan(self):
        norma = modelo_metadatos.normalizar({}, {"fabricante": "qwen"})
        self.assertEqual(norma["fabricante"], "qwen")


class TestFabricantes(unittest.TestCase):
    def test_org_conocido(self):
        self.assertEqual(fabricantes.fabricante_de("Qwen/Qwen3.5-0.8B"), "qwen")
        self.assertEqual(fabricantes.fabricante_de("meta-llama/Llama-3.2"), "meta")

    def test_repo_desconocido(self):
        self.assertIsNone(fabricantes.fabricante_de("org/modelo-desconocido-xyz"))

    def test_tabla_y_aliases(self):
        tabla = fabricantes.tabla()
        self.assertIn("qwen", tabla)
        self.assertIn("qwen", fabricantes.aliases_de("qwen"))
        self.assertEqual(fabricantes.nombre_de("qwen"), "Qwen (Alibaba)")


class TestParametrosEmpaquetados(unittest.TestCase):
    """Un repositorio MLX empaquetado o cuantizado publica en Hugging Face los pesos ya comprimidos como si fueran
    parámetros: el total sale del config cuando lo supera claramente, y el filtro de tamaño no se equivoca."""

    # Una mezcla de expertos de unos 30,5 mil millones según su config; cuantizada, puede declarar 6,5 o 12,6 mil millones.
    QWEN4 = {
        "num_hidden_layers": 48, "hidden_size": 2048, "num_attention_heads": 32, "num_key_value_heads": 4,
        "head_dim": 128, "num_experts": 128, "num_experts_per_tok": 8, "moe_intermediate_size": 768,
        "vocab_size": 151936, "max_position_embeddings": 40960, "decoder_sparse_step": 1,
        "mlp_only_layers": [], "tie_word_embeddings": False, "model_type": "qwen3_moe",
        "quantization": {"group_size": 64, "bits": 4},
    }

    def test_sin_cuantizar_manda_lo_de_hugging_face(self):
        # Un modelo auxiliar lleva las medidas del grande y muchos menos pesos: su config daría casi el doble.
        config = {k: v for k, v in self.QWEN4.items() if k != "quantization"}
        info = {"safetensors_total": 2_770_000_000, "archivos": [{"ruta": "model.safetensors", "tam": 5_540_000_000}]}
        self.assertIsNone(modelo_metadatos.parametros_del_config(info, config))

    def test_un_config_que_no_dice_su_compresion_se_nota_en_lo_que_ocupan_los_pesos(self):
        from gestor_modelos import ajuste
        config = {k: v for k, v in self.QWEN4.items() if k != "quantization"}
        info = {"safetensors_total": 6_916_315_016, "archivos": [{"ruta": "model.safetensors", "tam": 6_997_632_491}]}
        self.assertEqual(modelo_metadatos.parametros_del_config(info, config), ajuste.parametros_totales(config))

    def test_el_filtro_de_tamano_encuentra_un_recomendado_empaquetado(self):
        from gestor_modelos import recomendaciones
        total = recomendaciones._total_efectivo({"safetensors_total": 6_500_000_000}, self.QWEN4)
        facetas = modelo_metadatos.extraer_recomendado({"repo": "o/m", "formato": "mlx", "parametros_totales": total})
        self.assertGreaterEqual(facetas["parametros_totales"], 30_000_000_000)

    def test_la_ficha_de_descubrir_da_los_parametros_de_verdad(self):
        from gestor_modelos import ajuste, explorar
        info = {"repo": "o/m-mlx-4bit", "sha": "a" * 40, "archivos": [], "tags": [], "config": dict(self.QWEN4),
                "safetensors_total": 6_500_000_000}
        with mock.patch.object(explorar, "_encaje_hf"):
            ficha = explorar._hf_info(info, card=None, get=None)
        self.assertEqual(ficha["parametros"], ajuste.parametros_totales(self.QWEN4))

    def test_el_total_sale_del_config_cuando_hf_cuenta_los_pesos_comprimidos(self):
        from gestor_modelos import ajuste
        total = ajuste.parametros_totales(self.QWEN4)
        activos = ajuste.parametros_activos(self.QWEN4, total)
        self.assertGreater(total, 30_000_000_000)
        for dado in (6_500_000_000, 12_600_000_000):
            info = {"repo": "Youssofal/Qwen4-35B-A3B-MTPLX", "archivos": [], "tags": [],
                    "config": dict(self.QWEN4), "safetensors_total": dado}
            self.assertEqual(modelo_metadatos.parametros_del_config(info, self.QWEN4), total)
            extra = modelo_metadatos.extraer_ficha(info)
            self.assertEqual(extra.get("parametros_totales"), total)
            self.assertEqual(extra.get("parametros_activos"), activos)

    def test_un_denso_coherente_conserva_el_total_de_hf(self):
        from gestor_modelos import ajuste
        denso = {"num_hidden_layers": 32, "hidden_size": 4096, "num_attention_heads": 32, "num_key_value_heads": 8,
                 "intermediate_size": 14336, "vocab_size": 128256, "quantization": {"bits": 8}}
        total = ajuste.parametros_totales(denso)
        self.assertLess(total, 7_000_000_000 * 1.5)
        info = {"repo": "o/denso", "archivos": [], "tags": [], "config": denso, "safetensors_total": 7_000_000_000}
        self.assertIsNone(modelo_metadatos.parametros_del_config(info, denso))
        self.assertEqual(modelo_metadatos.extraer_ficha(info).get("parametros_totales"), 7_000_000_000)

    def test_sin_config_o_sin_total_valido_no_cambia_nada(self):
        self.assertIsNone(modelo_metadatos.parametros_del_config({"safetensors_total": 6_500_000_000}, {}))
        self.assertIsNone(modelo_metadatos.parametros_del_config({"safetensors_total": 6_500_000_000}, None))
        self.assertIsNone(modelo_metadatos.parametros_del_config({}, self.QWEN4))
        for raro in (True, None, "6500000000", 0, -1):
            self.assertIsNone(modelo_metadatos.parametros_del_config({"safetensors_total": raro}, self.QWEN4), raro)

    def test_el_calculo_de_recomendados_usa_el_total_del_config(self):
        from gestor_modelos import ajuste, recomendaciones
        total = ajuste.parametros_totales(self.QWEN4)
        for dado in (6_500_000_000, 12_600_000_000):
            info = {"safetensors_total": dado}
            self.assertEqual(recomendaciones._total_efectivo(info, self.QWEN4), total)
        denso = {"num_hidden_layers": 32, "hidden_size": 4096, "num_attention_heads": 32, "num_key_value_heads": 8,
                 "intermediate_size": 14336, "vocab_size": 128256, "quantization": {"bits": 8}}
        self.assertEqual(recomendaciones._total_efectivo({"safetensors_total": 7_000_000_000}, denso),
                         7_000_000_000)


if __name__ == "__main__":
    unittest.main()
