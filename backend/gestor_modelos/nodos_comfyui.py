"""Fichas de los nodos propios de ComfyUI sin arrancar su servidor ni cargar modelos.

Se ejecuta con el Python del venv de ComfyUI: `python nodos_comfyui.py <ComfyUI> <carpeta base> <salida.json>`. Escribe
{clase: {input, input_order, output, output_node, api_node}}, lo mismo que daría `/object_info`. Los nodos de pago en la
nube se cargan solo para poder nombrarlos; no se instancia ninguno.
"""
import asyncio
import json
import os
import sys


def ficha(clase) -> dict:
    if hasattr(clase, "GET_NODE_INFO_V1"):
        info = clase.GET_NODE_INFO_V1()
        return {k: info.get(k) for k in ("input", "input_order", "output", "output_node", "api_node")}
    entradas = clase.INPUT_TYPES()
    return {"input": entradas, "input_order": {k: list(v) for k, v in entradas.items()}, "output": clase.RETURN_TYPES,
            "output_node": bool(getattr(clase, "OUTPUT_NODE", False)), "api_node": bool(getattr(clase, "API_NODE", False))}


async def main(raiz: str, base: str, salida: str) -> None:
    sys.argv = [os.path.join(raiz, "main.py"), "--cpu", "--offline", "--disable-all-custom-nodes", "--base-directory", base]
    sys.path.insert(0, raiz)
    import comfy.options
    comfy.options.enable_args_parsing()
    from unittest.mock import MagicMock

    import nodes
    import server
    server.PromptServer.instance = MagicMock()   # algunos nodos registran sus rutas web al importarse
    await nodes.init_extra_nodes(init_custom_nodes=False, init_api_nodes=True)
    fichas = {}
    for nombre, clase in nodes.NODE_CLASS_MAPPINGS.items():
        try:
            fichas[nombre] = json.loads(json.dumps(ficha(clase), default=str))
        except Exception as e:   # noqa: BLE001 — un nodo que no sabe describirse no impide usar los demás
            print(f"{nombre}: {type(e).__name__}", file=sys.stderr)
    with open(salida, "w", encoding="utf-8") as f:
        json.dump(fichas, f, ensure_ascii=False)


if __name__ == "__main__":
    asyncio.run(main(*sys.argv[1:4]))
