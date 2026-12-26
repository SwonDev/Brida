"""Arranque de vllm-mlx (paquete `vllm-mlx` de PyPI, Apache-2.0), que sirve la API de OpenAI sobre MLX.

Comparte con Rapid-MLX las comprobaciones previas, la lista blanca del entorno y la sesión junto a su runtime. Es
propio de este motor:

  · Se arranca por su módulo y no por el script `vllm-mlx`, con el registro en WARNING puesto antes de importarlo: en
    INFO copia el principio de cada petición y no tiene ninguna opción para evitarlo.

  · `--offline`: solo sirve lo que ya está en la biblioteca.

  · Sus topes de fábrica cortan una respuesta a los 300 s y rechazan pedir más de 32768 tokens. El límite lo pone
    quien pide y el contexto del modelo.
"""
from __future__ import annotations

from . import claves_motor, lanzador_rapid_mlx as comun

MOTOR = "vllm-mlx"
NOMBRE = "vllm-mlx"
# Lo fija Brida: un argumento extra del catálogo no puede cambiar dónde escucha, qué sirve ni ejecutar código ajeno.
RESERVADOS = ("--host", "--port", "--served-model-name", "--models-config", "--trust-remote-code",
              "--api-key")
FIJOS = ("--offline", "--timeout", "3600", "--max-request-tokens", "1048576")
# Su clave solo se le puede dar en la orden, que `ps` enseña: la recoge del entorno ya dentro del proceso.
ARRANQUE = (f"import os, sys; clave = os.environ.pop('{claves_motor.VARIABLE}', None); "
            "sys.argv += ['--api-key=' + clave] if clave else []; "
            "import logging; logging.basicConfig(level=logging.WARNING); "
            "from vllm_mlx.cli import main; main()")


def entorno_servidor(raiz: str | None = None) -> dict[str, str]:
    return comun.entorno_servidor(raiz or comun.raiz_sesion(MOTOR, NOMBRE), propias=())


def comando(spec: dict, ident: str, puerto: int) -> list[str]:
    """Orden de arranque de `ident` en `puerto`, solo en loopback."""
    python, pesos = comun.python_y_pesos(spec, ident, puerto, MOTOR, NOMBRE)
    return orden(python, pesos, ident, puerto, comun.argumentos_extra(spec, RESERVADOS))


def orden(python: str, pesos: str, ident: str, puerto: int, extra: list[str] | tuple = ()) -> list[str]:
    return [python, "-P", "-c", ARRANQUE, "serve", pesos, "--host", comun.HOST_LOCAL, "--port", str(puerto),
            "--served-model-name", ident, *FIJOS, *extra]
