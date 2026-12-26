"""Decodificación completa y acotada de imágenes con Pillow.

`descripcion_imagen` lo lanza en un subproceso con el Python del venv gestionado del motor
(mlx-vlm trae Pillow) antes de ejecutar el VLM: `Image.open` → `verify()` → reabrir →
`load()`, con `Image.MAX_IMAGE_PIXELS` fijado a esos topes y los avisos de bomba de
descompresión convertidos en error. Solo lee la imagen: no escribe nada y no usa red.

Uso: `python -I descripcion_imagen_validador.py <max_lado> <max_pixeles> <ruta>`

Imprime una línea JSON: `{"ok": true, "ancho": W, "alto": H}` o
`{"error": {"codigo": "imagen" | "motor", "mensaje": ...}}`. Sale 0 si la imagen es
admisible y 2 si no. Un `codigo: motor` significa que el motor instalado no puede
decodificar (falta Pillow en su venv): nunca un falso «imagen corrupta».
"""
from __future__ import annotations

import json
import sys
import warnings


def _falla(codigo: str, mensaje: str) -> int:
    print(json.dumps({"error": {"codigo": codigo, "mensaje": mensaje}}, ensure_ascii=False))
    return 2


def main(argv: list[str]) -> int:
    if len(argv) != 4:
        return _falla("entrada", "uso: validador <max_lado> <max_pixeles> <ruta>")
    try:
        max_lado, max_pixeles = int(argv[1]), int(argv[2])
    except ValueError:
        return _falla("entrada", "los topes de validación deben ser enteros")
    ruta = argv[3]
    try:
        from PIL import Image
    except ImportError:
        return _falla("motor", "falta Pillow en el runtime gestionado del motor; "
                               "Brida debe reinstalar mlx-vlm")
    Image.MAX_IMAGE_PIXELS = max_pixeles
    warnings.simplefilter("error", Image.DecompressionBombWarning)
    try:
        with Image.open(ruta) as im:
            ancho, alto = im.size
            if ancho <= 0 or alto <= 0:
                return _falla("imagen", "la imagen no tiene dimensiones válidas")
            if ancho > max_lado or alto > max_lado:
                return _falla("imagen", f"la imagen supera el tope de {max_lado} px de lado")
            if ancho * alto > max_pixeles:
                return _falla("imagen", "la imagen supera el tope total de píxeles")
            im.verify()
        with Image.open(ruta) as im:
            im.load()
    except (Image.DecompressionBombWarning, Image.DecompressionBombError):
        return _falla("imagen", "la imagen es demasiado grande para decodificarla con seguridad")
    except Exception as exc:
        return _falla("imagen", f"la imagen no se puede decodificar: {exc}")
    print(json.dumps({"ok": True, "ancho": ancho, "alto": alto}))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))