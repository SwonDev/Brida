"""Clasificador MoE y formato en el backend.

Señales de más fiable a menos: cabecera GGUF (lectura acotada, sin pesos) → config.json
(num_experts / num_local_experts / n_routed_experts / moe_* / model_type de familia MoE) →
nombre (patrón de parámetros activos «NNB-AKB» o «MoE» explícito). Si ninguna señal aporta,
la faceta «moe» queda en None (el contrato de la app: null en las facetas booleanas). Formato por extensión y estructura: .gguf → gguf; MLX por
config.json + *.safetensors con cuantización MLX o por motor MLX; safetensors para el resto;
si no, «otro».
"""
from __future__ import annotations

import json
import os
import shutil
import struct
import sys
import tempfile
import unittest

LIB = os.environ.get("GESTOR_LIB") or os.path.join(os.path.dirname(__file__), "..", "..")
sys.path.insert(0, os.path.realpath(LIB))

from gestor_modelos import modelo_metadatos  # noqa: E402

TAM = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}


def _construir_gguf(expert_count=None, expert_used_count=None, nombre="fixture"):
    """Cabecera GGUF sintética: general.architecture + general.name + claves expert_*."""
    claves = [("general.architecture", 8, b"fixture_arch"),
              ("general.name", 8, nombre.encode())]
    if expert_count is not None:
        claves.append(("fixture_arch.expert_count", 4, struct.pack("<I", expert_count)))
    if expert_used_count is not None:
        claves.append(("fixture_arch.expert_used_count", 4, struct.pack("<I", expert_used_count)))

    def claves_bytes(clave, tipo, valor):
        b = struct.pack("<Q", len(clave)) + clave.encode("utf-8")
        b += struct.pack("<I", tipo)
        if tipo == 8:
            b += struct.pack("<Q", len(valor)) + valor
        else:
            b += valor
        return b

    cuerpo = b"".join(claves_bytes(clave, tipo, valor) for clave, tipo, valor in claves)
    header = b"GGUF" + struct.pack("<I", 3) + struct.pack("<Q", 1) + struct.pack("<Q", len(claves))
    return header + cuerpo


def _gguf_en_disco(ruta, expert_count=None, expert_used_count=None):
    with open(ruta, "wb") as f:
        f.write(_construir_gguf(expert_count, expert_used_count))


class FixtureDir(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="p12b-", dir=tempfile.gettempdir())

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)


class TestCabeceraGguf(FixtureDir):
    def test_expert_count_mayor_uno_es_moe(self):
        ruta = os.path.join(self.tmp, "modelo.gguf")
        _gguf_en_disco(ruta, expert_count=128, expert_used_count=8)
        self.assertEqual(modelo_metadatos.moe_de_gguf(ruta), True)

    def test_expert_count_uno_es_denso(self):
        ruta = os.path.join(self.tmp, "modelo.gguf")
        _gguf_en_disco(ruta, expert_count=1, expert_used_count=1)
        self.assertEqual(modelo_metadatos.moe_de_gguf(ruta), False)

    def test_cabecera_sin_claves_expert_no_dice_nada(self):
        ruta = os.path.join(self.tmp, "modelo.gguf")
        _gguf_en_disco(ruta)
        self.assertIsNone(modelo_metadatos.moe_de_gguf(ruta))

    def test_cabecera_malformada_no_rompe(self):
        ruta = os.path.join(self.tmp, "modelo.gguf")
        with open(ruta, "wb") as f:
            f.write(b"GGUF" + b"\x00" * 3)
        self.assertIsNone(modelo_metadatos.moe_de_gguf(ruta))

    def test_archivo_ausente_no_rompe(self):
        self.assertIsNone(modelo_metadatos.moe_de_gguf(os.path.join(self.tmp, "no.gguf")))

    def test_lectura_acotada_con_cabecera_grande(self):
        # Una clave grande antes de expert_count: con el tope de 4 MiB la clave no entra.
        ruta = os.path.join(self.tmp, "grande.gguf")
        clave = b"general.architecture"
        valor = b"a" * (5 * 1024 * 1024)
        cuerpo = struct.pack("<Q", len(clave)) + clave + struct.pack("<I", 8)
        cuerpo += struct.pack("<Q", len(valor)) + valor
        cuerpo += struct.pack("<Q", len(b"fixture_arch.expert_count")) + b"fixture_arch.expert_count" + struct.pack("<I", 4)
        cuerpo += struct.pack("<I", 128)
        with open(ruta, "wb") as f:
            f.write(b"GGUF" + struct.pack("<I", 3) + struct.pack("<Q", 1) + struct.pack("<Q", 2) + cuerpo)
        self.assertIsNone(modelo_metadatos.moe_de_gguf(ruta))


class TestConfigMoE(FixtureDir):
    def test_num_experts(self):
        ruta = os.path.join(self.tmp, "config.json")
        with open(ruta, "w") as f:
            json.dump({"num_experts": 8, "hidden_size": 256}, f)
        self.assertEqual(modelo_metadatos._moe_de_config(modelo_metadatos.util.leer_json(ruta, None)), True)

    def test_n_routed_experts_sobre_uno(self):
        self.assertEqual(modelo_metadatos._moe_de_config({"n_routed_experts": 128}), True)

    def test_claves_moe_cualesquiera(self):
        self.assertEqual(modelo_metadatos._moe_de_config({"moe_intermediate_size": 1536}), True)

    def test_familia_moe_por_model_type(self):
        self.assertEqual(modelo_metadatos._moe_de_config({"model_type": "qwen3_moe"}), True)
        self.assertEqual(modelo_metadatos._moe_de_config({"model_type": "mixtral"}), True)

    def test_denso_con_parametros(self):
        config = {"architectures": ["Qwen3ForCausalLM"], "hidden_size": 256,
                  "num_hidden_layers": 4, "intermediate_size": 1024,
                  "num_attention_heads": 4, "num_key_value_heads": 2,
                  "max_position_embeddings": 131072}
        self.assertEqual(modelo_metadatos._moe_de_config(config), False)

    def test_sin_señal_sin_parametros(self):
        self.assertIsNone(modelo_metadatos._moe_de_config({"hidden_size": 256}))


class TestOrdenDeSenales(FixtureDir):
    """Jerarquía: cabecera GGUF → config.json → nombre. Un conflicto se resuelve a favor de la
    señal más fiable, nunca del nombre."""

    DENSO = {"architectures": ["Qwen3ForCausalLM"], "hidden_size": 256,
             "num_hidden_layers": 4, "intermediate_size": 1024,
             "num_attention_heads": 4, "num_key_value_heads": 2,
             "max_position_embeddings": 131072}

    def _carpeta_con_config(self, nombre, config):
        carpeta = os.path.join(self.tmp, nombre)
        os.mkdir(carpeta)
        with open(os.path.join(carpeta, "config.json"), "w") as f:
            json.dump(config, f)
        return carpeta

    def test_conflicto_config_denso_gana_al_nombre_30b_a3b(self):
        carpeta = self._carpeta_con_config("conflicto", self.DENSO)
        spec = {"nombre": "Modelo inventado 30B-A3B", "pesos": carpeta}
        self.assertIs(modelo_metadatos.moe_de(spec, ident="modelo-inventado-30b-a3b"), False)
        self.assertIs(modelo_metadatos.extraer_inventario(spec, ident="modelo-inventado-30b-a3b")["moe"], False)

    def test_cabecera_gguf_densa_gana_al_config_moe(self):
        carpeta = os.path.join(self.tmp, "gguf-denso")
        os.mkdir(carpeta)
        _gguf_en_disco(os.path.join(carpeta, "modelo.gguf"), expert_count=1, expert_used_count=1)
        with open(os.path.join(carpeta, "config.json"), "w") as f:
            json.dump({"num_experts": 8, "num_experts_per_tok": 2}, f)
        self.assertIs(modelo_metadatos.moe_de({"pesos": carpeta}), False)

    def test_cabecera_gguf_moe_gana_al_config_denso(self):
        carpeta = self._carpeta_con_config("gguf-moe", self.DENSO)
        _gguf_en_disco(os.path.join(carpeta, "modelo.gguf"), expert_count=128, expert_used_count=8)
        self.assertIs(modelo_metadatos.moe_de({"pesos": carpeta, "nombre": "Llama 8B"}), True)

    def test_sin_config_el_nombre_sigue_siendo_senal(self):
        self.assertIs(modelo_metadatos.moe_de({"nombre": "Hy-MT3 30B-A3B"}, ident="hy-mt3"), True)


class TestNombreMoE(FixtureDir):
    def test_patron_activos_y_moe_explicito(self):
        spec = {"nombre": "Hy-MT3 30B-A3B (traducción)"}
        self.assertEqual(modelo_metadatos.moe_de(spec, ident="hy-mt3-30b-a3b"), True)
        self.assertEqual(modelo_metadatos.moe_de({"nombre": "MoE 27B"}, ident="x"), True)

    def test_nombre_sin_señal(self):
        self.assertIsNone(modelo_metadatos.moe_de({"nombre": "Llama 8B"}, ident="llama-8b"))


class TestFormato(FixtureDir):
    def test_gguf_por_extension(self):
        ruta = os.path.join(self.tmp, "m.gguf")
        open(ruta, "wb").close()
        self.assertEqual(modelo_metadatos._formato_de({"pesos": ruta, "motor": "omlx"}), "gguf")

    def test_gguf_en_carpeta_gana_al_motor_mlx(self):
        carpeta = os.path.join(self.tmp, "carpeta")
        os.mkdir(carpeta)
        open(os.path.join(carpeta, "m.gguf"), "wb").close()
        self.assertEqual(modelo_metadatos._formato_de({"pesos": carpeta, "motor": "mlx-serve"}), "gguf")

    def test_mlx_por_motor(self):
        carpeta = os.path.join(self.tmp, "mxl")
        os.mkdir(carpeta)
        open(os.path.join(carpeta, "model.safetensors"), "wb").close()
        self.assertEqual(modelo_metadatos._formato_de({"pesos": carpeta, "motor": "omlx"}), "mlx")

    def test_mlx_por_quant_en_config_y_safetensors(self):
        carpeta = os.path.join(self.tmp, "mxl")
        os.mkdir(carpeta)
        open(os.path.join(carpeta, "model.safetensors"), "wb").close()
        with open(os.path.join(carpeta, "config.json"), "w") as f:
            json.dump({"quantization": {"bits": 4}}, f)
        self.assertEqual(modelo_metadatos._formato_de({"pesos": carpeta, "motor": "magnitude"}), "mlx")

    def test_safetensors_el_resto(self):
        carpeta = os.path.join(self.tmp, "mxl")
        os.mkdir(carpeta)
        open(os.path.join(carpeta, "model.safetensors"), "wb").close()
        self.assertEqual(modelo_metadatos._formato_de({"pesos": carpeta, "motor": "otra-cosa"}), "safetensors")

    def test_otro_sin_señales(self):
        carpeta = os.path.join(self.tmp, "qwegn")
        os.mkdir(carpeta)
        open(os.path.join(carpeta, "model.qlsa"), "wb").close()
        self.assertEqual(modelo_metadatos._formato_de({"pesos": carpeta, "motor": "qwegn"}), "otro")

    def test_sin_archivos_con_motor_mlx_es_mlx(self):
        self.assertEqual(modelo_metadatos._formato_de({"pesos": os.path.join(self.tmp, "no"), "motor": "omlx"}), "mlx")

    def test_motor_mlx_por_nombre_del_motor(self):
        self.assertEqual(modelo_metadatos._formato_de({"motor": "haru-mlx"}), "mlx")

    def test_extension_del_id_sin_pesos_locales(self):
        # Entradas de ComfyUI sin ruta de pesos: la extensión del id es la evidencia.
        self.assertEqual(modelo_metadatos._formato_de({"id": "diffusion_models/x.gguf", "motor": "comfyui"}), "gguf")
        self.assertEqual(modelo_metadatos._formato_de({"id": "checkpoints/y.safetensors", "motor": "comfyui"}), "safetensors")

    def test_extension_gana_al_motor_no_mlx(self):
        # La extensión manda sobre cualquier señal de motor.
        ruta = os.path.join(self.tmp, "m.gguf")
        open(ruta, "wb").close()
        self.assertEqual(modelo_metadatos._formato_de({"pesos": ruta, "motor": "llamacpp"}), "gguf")
        carpeta = os.path.join(self.tmp, "carpeta")
        os.mkdir(carpeta)
        open(os.path.join(carpeta, "m.safetensors"), "wb").close()
        self.assertEqual(modelo_metadatos._formato_de({"pesos": carpeta, "motor": "mflux"}), "safetensors")

    def test_motor_no_mlx_sin_archivos_es_otro(self):
        # Fuera del MLX, el motor no decide el formato («formato» venía del
        # mapa, que solo acepta el motor MLX).
        self.assertEqual(modelo_metadatos._formato_de({"motor": "llamacpp"}), "otro")
        self.assertEqual(modelo_metadatos._formato_de({"motor": "atomic"}), "otro")
        self.assertEqual(modelo_metadatos._formato_de({"motor": "strata"}), "otro")
        self.assertEqual(modelo_metadatos._formato_de({"motor": "mflux"}), "otro")
        self.assertEqual(modelo_metadatos._formato_de({"motor": "idol-sdk"}), "otro")


class TestInventarioSinDato(FixtureDir):
    def test_sin_señal_moe_es_null(self):
        # El contrato de la app espera null en las facetas booleanas («sin dato»
        # solo para las facetas de texto y la presentación).
        extra = modelo_metadatos.extraer_inventario(
            {"motor": "qwegn", "contexto": 131072, "vision": False,
             "pesos": os.path.join(self.tmp, "otro.qlsa")})
        self.assertIsNone(extra["moe"])

    def test_moe_desde_cabecera_gguf_en_carpeta(self):
        carpeta = os.path.join(self.tmp, "moe-gguf")
        os.mkdir(carpeta)
        _gguf_en_disco(os.path.join(carpeta, "modelo.gguf"), expert_count=128, expert_used_count=8)
        extra = modelo_metadatos.extraer_inventario(
            {"motor": "llamacpp", "contexto": 131072, "vision": False, "pesos": carpeta})
        self.assertEqual(extra["moe"], True)
        self.assertEqual(extra["formato"], "gguf")


if __name__ == "__main__":
    unittest.main()
