"""Ejecutor de «Describir imagen». Corre con el Python del runtime gestionado de mlx-vlm
(`python -I`) y no importa nada del gestor.

Lee una configuración por stdin (JSON) y emite una línea JSON por stdout:
  {"texto": "..."}                                  descripción generada
  {"error": {"codigo": "...", "mensaje": "..."}}    fallo tipado (carga, imagen…)
Todo lo que impriman mlx-vlm y sus dependencias va a stderr. Sin red: quien lanza pone
HF_HUB_OFFLINE=1 y TRANSFORMERS_OFFLINE=1, y el modelo se carga desde su ruta local de
snapshot con `trust_remote_code=False`; ningún identificador de Hugging Face llega aquí.

Configuración:
  {"modelo": "<ruta-local>", "imagen": "<ruta-local>", "prompt": "...",
   "max_tokens": 64, "temperatura": 0}
"""
import json
import os
import sys


def main() -> int:
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    try:
        conf = json.loads(sys.stdin.read())
        modelo_ruta, imagen = conf["modelo"], conf["imagen"]
        if not os.path.isdir(modelo_ruta) or not os.path.isfile(imagen):
            raise ValueError("rutas del ejecutor no válidas")
        from mlx_vlm import generate, load
        from mlx_vlm.prompt_utils import apply_chat_template
        from mlx_vlm.utils import load_config
        modelo, procesador = load(modelo_ruta, trust_remote_code=False)
        config = load_config(modelo_ruta)
        prompt = apply_chat_template(procesador, config,
                                     [{"role": "user", "content": conf["prompt"]}], num_images=1)
        salida = generate(modelo, procesador, prompt, [imagen],
                          max_tokens=int(conf["max_tokens"]),
                          temperature=float(conf["temperatura"]), verbose=False)
        texto = str(getattr(salida, "text", salida) or "").strip()
        print(json.dumps({"texto": texto}, ensure_ascii=False))
        return 0 if texto else 3
    except Exception:  # noqa: BLE001 — el motivo viaja tipado; el volcado técnico queda en stderr
        print(json.dumps({"error": {"codigo": "modelo",
                                    "mensaje": "el modelo no se pudo cargar o generar"}},
                         ensure_ascii=False))
        import traceback
        traceback.print_exc(file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())