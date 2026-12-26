"""Lo más corto del trabajo de un motor, con el Python del propio motor. Lo lanza `prueba_oficio`.

Recibe por la entrada un JSON con lo que hay que hacer y termina con una línea `HECHO <qué>`. Importar no basta: Haru importaba
bien con una versión de `tokenizers` con la que no podía leer ni una frase."""
from __future__ import annotations

import importlib.util
import json
import os
import sys

PALABRA = "Brida"   # la que conoce el tokenizador de muestra
TRAMAS_MAXIMAS = 40   # unos cinco segundos: de sobra para la primera palabra


def _haru_lee(conf: dict) -> str:
    sys.path.insert(0, conf["codigo"])
    from pathlib import Path

    from haru_mlx.config import HaruConfig
    from haru_mlx.prompt import system_prompt_ids
    from haru_mlx.sampling import StreamDetokenizer
    from tokenizers import Tokenizer

    HaruConfig.from_file(Path(conf["muestra"]) / "config.json")
    tokenizador = Tokenizer.from_file(os.path.join(conf["muestra"], "tokenizer.json"))
    fichas = system_prompt_ids(tokenizador, PALABRA)
    texto = StreamDetokenizer(tokenizador, set())
    if not fichas or not "".join(texto.push(f) for f in fichas).strip():
        raise RuntimeError("no convierte una frase en fichas y de vuelta")
    return "lee una frase"


def carga(conf: dict) -> str:
    """Sin modelo: el motor lee un tokenizador y una configuración de muestra como leería los de un modelo."""
    if conf.get("codigo"):
        return _haru_lee(conf)
    muestra = conf["muestra"]
    if importlib.util.find_spec("transformers"):
        from transformers import AutoConfig, AutoTokenizer

        AutoConfig.from_pretrained(muestra)
        tokenizador = AutoTokenizer.from_pretrained(muestra)
        fichas = tokenizador(PALABRA)["input_ids"]
        if list(fichas) != [2] or PALABRA not in tokenizador.decode(fichas):
            raise RuntimeError("el tokenizador de muestra no lee una frase")
        return "lee un tokenizador y una configuración"
    if importlib.util.find_spec("tokenizers"):
        from tokenizers import Tokenizer

        if list(Tokenizer.from_file(os.path.join(muestra, "tokenizer.json")).encode(PALABRA).ids) != [2]:
            raise RuntimeError("el tokenizador de muestra no lee una frase")
        return "lee un tokenizador"
    return "no usa tokenizador"


def haru(conf: dict) -> str:
    """Con los pesos: la primera palabra de una conversación, con su audio."""
    sys.path.insert(0, conf["codigo"])
    import numpy as np
    from haru_mlx import DuplexConfig, DuplexSession, HaruModel

    sesion = DuplexSession(HaruModel.from_pretrained(conf["modelo"]), system_prompt=conf["sistema"],
                           config=DuplexConfig(seed=0, speak_first=True))
    trama, dicho = sesion.start(), ""
    for _ in range(TRAMAS_MAXIMAS):
        if not len(trama.audio) or not np.isfinite(trama.audio).all():
            raise RuntimeError("no da audio")
        dicho += trama.text or ""
        if dicho.strip():
            return "dice una palabra"
        trama = sesion.step(np.zeros(sesion.frame_samples, dtype=np.float32))
    raise RuntimeError("no dice ni una palabra")


def vision(conf: dict) -> str:
    """Un modelo de visión: una respuesta de una ficha."""
    from mlx_vlm import generate, load
    from mlx_vlm.prompt_utils import apply_chat_template
    from mlx_vlm.utils import load_config

    modelo, procesador = load(conf["modelo"])
    prompt = apply_chat_template(procesador, load_config(conf["modelo"]), [{"role": "user", "content": PALABRA}], num_images=0)
    if not getattr(generate(modelo, procesador, prompt, None, max_tokens=1, verbose=False), "generation_tokens", 0):
        raise RuntimeError("no genera ni una ficha")
    return "responde"


if __name__ == "__main__":
    peticion = json.load(sys.stdin)
    print("HECHO", {"carga": carga, "haru": haru, "vision": vision}[peticion["hacer"]](peticion), flush=True)
