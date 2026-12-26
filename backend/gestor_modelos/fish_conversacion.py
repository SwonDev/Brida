"""Fish Realtime1-Mini: la segunda opción de la conversación en vivo, por su puerto MLX (`mlx_audio.sts.fish_realtime`).

Por qué se ofrece y con qué límites:
- funciona en Apple Silicon desde mlx-audio 0.6.12, con tres modelos residentes: el que escucha y piensa (Thinker), el
  que decide de quién es el turno (ATD) y el que habla (S2 Pro);
- sus autores midieron unos 61 GB con el Thinker cuantizado a 8 bits al cargarlo y 93 GB sin cuantizar: aquí se usa el de
  8 bits y solo arranca si caben sin desplazar a nadie;
- el Thinker solo entiende y contesta en inglés y chino. Por eso nunca es el predeterminado: en español conversan Haru o
  el dictado elegido, un modelo de texto y la voz elegida;
- los tres pesan unos 93 GB de descarga. El Thinker y el ATD van con la licencia de la comunidad de Fish Audio y S2 Pro
  con una de investigación, así que el conjunto no sirve para uso comercial.

El servicio es el de Haru (`haru_servicio`), con el mismo protocolo, guardia y filtro; cambia la sesión (`fish_sesion`).

Se mide con `conversacion_banco`, que también mide Haru.
"""
from __future__ import annotations

import os

from . import generar, idioma, motores

ID = "fish"
MOTOR = "mlx-audio"
MODELO = "fishaudio/realtime1-mini-thinker"
PAPELES = ("fish-thinker", "fish-atd", "fish-voz")
BITS = 8
# Los 61 GB medidos por sus autores más lo que crecen las cachés de la conversación.
MEMORIA_BYTES = 64 * 1024 ** 3
MAX_TEXTO_REFERENCIA = 2000


def preparar() -> dict:
    """Lo que el servicio necesita para arrancar con Fish. Falla si falta el motor o algún peso."""
    binario = motores.binario(MOTOR)
    python = os.path.join(os.path.dirname(binario or ""), "python")
    if not binario or not os.path.isfile(python):
        raise generar.ErrorEntrada("motor", idioma.texto("fish_falta_motor"))
    try:
        pesos = generar._pesos_motor(MOTOR, papeles=PAPELES)
    except RuntimeError as e:
        raise generar.ErrorEntrada("recurso", idioma.texto("fish_faltan_pesos")) from e
    return {"python": python, "modelo": MODELO, "memoria_bytes": MEMORIA_BYTES,
            "conf": {"conversador": ID, "modelo": pesos["fish-thinker"], "atd": pesos["fish-atd"],
                     "voz": pesos["fish-voz"], "bits": BITS}}
