"""Lanzador de MFLUX con la pila de qlip-mlx. Lo ejecuta el Python del entorno de MFLUX.

Uso: python mflux_qlip_lanzador.py --orden mflux-generate[...] <argumentos de la orden>

Hace en tiempo de ejecución, sin bifurcar MFLUX ni tocar sus archivos (igual que el ejemplo oficial
`examples/zimage_turbo.py` de qlip-mlx):
  1. la atención del transformador pasa por `sage_attention` (solo con cabeza de 128 y sin máscara);
  2. las lineales del transformador se convierten a W8A8 INT8 (`W8A8Linear`);
  3. se ejecuta la orden de MFLUX tal cual, con los mismos argumentos.

Si qlip-mlx no se puede usar, sale con código 3 y un mensaje claro: la generación no sigue a medias.
"""
from __future__ import annotations

import importlib
import importlib.metadata
import re
import sys

SALIDA_SIN_QLIP = 3
ORDEN_MFLUX = re.compile(r"mflux-generate[a-z0-9-]*\Z")
# La atención de FLUX.1 y de FLUX.2 pasa por este módulo (AttentionUtils.compute_attention).
MODULOS_ATENCION = ("mflux.models.flux.model.flux_transformer.common.attention_utils",)
# Los modelos que el gestor puede generar con MFLUX: se convierten sus lineales al construirse.
CLASES_MODELO = (
    "mflux.models.flux.variants.txt2img.flux:Flux1",
    "mflux.models.flux.variants.controlnet.flux_controlnet:Flux1Controlnet",
    "mflux.models.flux2.variants.txt2img.flux2_klein:Flux2Klein",
)


def _entrada_de(orden: str):
    """La entrada de consola de la orden en la distribución de MFLUX (su módulo y su función)."""
    for ep in importlib.metadata.distribution("mflux").entry_points:
        if ep.group == "console_scripts" and ep.name == orden:
            return ep.value
    raise SystemExit(f"la orden {orden} no es una entrada de la distribución de MFLUX")


def _parchear_atencion(qlip: dict) -> int:
    """Lleva la atención del transformador a `sage_attention`; devuelve cuántos módulos se han parcheado."""
    import mlx.core as mx

    parcheados = 0
    for nombre in MODULOS_ATENCION:
        try:
            modulo = importlib.import_module(nombre)
        except ImportError:
            continue
        original = getattr(modulo, "scaled_dot_product_attention", None)
        if original is None or getattr(original, "_qlip", False):
            continue

        def _sage(q, k, v, scale=None, mask=None, _original=original, _sage_attention=qlip["sage_attention"]):
            if isinstance(mask, str):   # «causal»: fuera de la pila de qlip
                return _original(q, k, v, scale=scale, mask=mask)
            trivial = mask is None or (mask.dtype != mx.bool_ and bool(mx.all(mask == 0)))
            if q.shape[-1] == 128 and trivial:
                return _sage_attention(q, k, v, scale=scale).astype(q.dtype)
            return _original(q, k, v, scale=scale, mask=mask)

        _sage._qlip = True
        modulo.scaled_dot_product_attention = _sage
        parcheados += 1
    return parcheados


def _conversion(qlip: dict):
    """La función que convierte a W8A8 las lineales de un módulo (`w8a8ize`), como en el ejemplo oficial:
    lineales ya cuantizadas por MFLUX (se des-cuantizan) y lineales en coma flotante (se cuantizan)."""
    import mlx.core as mx
    import numpy as np
    from mlx import nn

    def _a_w8a8(capa):
        if isinstance(capa, nn.QuantizedLinear):
            w = mx.dequantize(capa.weight, capa.scales, capa.biases, group_size=capa.group_size, bits=capa.bits)
        else:
            w = capa.weight
        w_i8, escala = qlip["quantize_weight_int8"](np.array(w.astype(mx.float32)))
        sesgo = getattr(capa, "bias", None)
        return qlip["W8A8Linear"](mx.array(w_i8), mx.array(escala),
                                  sesgo.astype(mx.bfloat16) if sesgo is not None else None)

    def _elegible(m) -> bool:
        if isinstance(m, nn.QuantizedLinear):
            out_f, in_f = m.scales.shape[0], m.weight.shape[1] * (32 // m.bits)
        elif isinstance(m, nn.Linear):
            out_f, in_f = m.weight.shape[0], m.weight.shape[1]
        else:
            return False
        return in_f % 64 == 0 and out_f % 64 == 0

    def w8a8ize(obj, n: int = 0) -> int:
        items = (obj.items() if isinstance(obj, (nn.Module, dict))
                 else enumerate(obj) if isinstance(obj, list) else ())
        for clave, hijo in list(items):
            if _elegible(hijo):
                nuevo = _a_w8a8(hijo)
                if isinstance(obj, (list, dict)):
                    obj[clave] = nuevo
                else:
                    setattr(obj, clave, nuevo)
                n += 1
            elif isinstance(hijo, (nn.Module, list, dict)):
                n = w8a8ize(hijo, n)
        return n

    return w8a8ize


def _envolver_init(original, w8a8ize):
    """El `__init__` de un modelo, con la conversión de su transformador justo después de cargar los pesos."""
    import mlx.core as mx

    def _init(self, *args, **kwargs):
        original(self, *args, **kwargs)
        transformador = getattr(self, "transformer", None)
        if transformador is None:
            return
        n = w8a8ize(transformador)
        mx.eval(transformador.parameters())
        print(f"qlip-mlx: {n} lineales del transformador en W8A8; atención en sage_attention", flush=True)

    _init._qlip = True
    return _init


def _parchear_modelos(qlip: dict) -> int:
    """Convierte las lineales del transformador al construir cada modelo; devuelve cuántos se han parcheado."""
    w8a8ize = _conversion(qlip)
    parcheados = 0
    for ruta in CLASES_MODELO:
        modulo, _, clase = ruta.partition(":")
        try:
            m = importlib.import_module(modulo)
        except ImportError:
            continue
        cls = getattr(m, clase, None)
        if cls is None or getattr(cls.__init__, "_qlip", False):
            continue
        cls.__init__ = _envolver_init(cls.__init__, w8a8ize)
        parcheados += 1
    return parcheados


def main(argv: list[str]) -> int:
    if len(argv) < 2 or argv[0] != "--orden" or not ORDEN_MFLUX.fullmatch(argv[1]):
        print("uso: mflux_qlip_lanzador.py --orden mflux-generate[...] <argumentos>", file=sys.stderr)
        return 2
    orden, argumentos = argv[1], argv[2:]
    try:
        import qlip_mlx
        from qlip_mlx import nn as qlip_nn
    except Exception as e:   # noqa: BLE001 — cualquier fallo al importar deja el mensaje claro
        print(f"qlip-mlx no se puede importar en el entorno de MFLUX ({type(e).__name__}: {e})", file=sys.stderr)
        return SALIDA_SIN_QLIP
    try:
        disponible = bool(qlip_mlx.is_available())
    except Exception as e:   # noqa: BLE001
        print(f"qlip_mlx.is_available() falló ({type(e).__name__}: {e})", file=sys.stderr)
        return SALIDA_SIN_QLIP
    if not disponible:
        print("qlip-mlx no se puede usar en esta máquina (necesita Apple M5 o posterior y macOS 26 o posterior)",
              file=sys.stderr)
        return SALIDA_SIN_QLIP
    qlip = {"sage_attention": qlip_mlx.sage_attention, "quantize_weight_int8": qlip_mlx.quantize_weight_int8,
            "W8A8Linear": qlip_nn.W8A8Linear}
    if not _parchear_atencion(qlip):
        print("no se encontró el módulo de atención de MFLUX que hay que parchear", file=sys.stderr)
        return SALIDA_SIN_QLIP
    _parchear_modelos(qlip)
    valor = _entrada_de(orden)
    modulo, _, funcion = valor.partition(":")
    sys.argv = [orden, *argumentos]
    getattr(importlib.import_module(modulo), funcion or "main")()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
