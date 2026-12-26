"""Tope de memoria cableada para megakernel-zoo, sin tocar su código (lo carga un `.pth` del entorno del motor).

El motor (engines/inkling-2-mini_m5max/offline-c/engine/api.py, línea 34, commit 95e315c8) hace
`mx.set_wired_limit(mx.device_info()["max_recommended_working_set_size"])`, ~108 GiB en este Mac. Con la variable
MK_TOPE_WIRED_GIB, `mlx.core.set_wired_limit` pasa a aplicar como mucho ese tope y lo deja escrito en la salida
(«[tope-wired] …»), que el lanzador guarda como prueba de que se aplicó. Sin la variable no hace nada.
"""
import os
import sys


def _instalar() -> None:
    tope = os.environ.get("MK_TOPE_WIRED_GIB")
    if not tope:
        return
    try:
        import mlx.core as mx
    except Exception:   # noqa: BLE001 — sin MLX no hay nada que limitar
        return
    original = mx.set_wired_limit
    limite = int(float(tope) * 2 ** 30)

    def set_wired_limit(n, _original=original, _limite=limite):
        aplicado = min(int(n), _limite)
        previo = _original(aplicado)
        print(f"[tope-wired] pedido {int(n) / 2 ** 30:.1f} GB, aplicado {aplicado / 2 ** 30:.1f} GB",   # unidad-literal: lo lee megakernel-actualizar
              file=sys.stderr, flush=True)
        return previo

    mx.set_wired_limit = set_wired_limit


_instalar()
