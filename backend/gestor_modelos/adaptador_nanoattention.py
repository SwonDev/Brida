"""Adaptador OpenAI de nanoattention con el id de modelo de mcode (p. ej. `inkling-2-mini`).

El adaptador de la revisión fijada (tools/inkling_adapter.py) sirve la ruta `flint`, la que espera el proveedor de
Graff, y rechaza cualquier petición cuyo `model` no sea esa. Este envoltorio fija `MODEL_ID` al id del catálogo antes
de arrancarlo; el adaptador upstream no se modifica. Las abreviaturas de argparse están desactivadas: un prefijo como
`--to` no puede reasignar `--tools` ni `--id`.

`--drop-knob NOMBRE` apaga un knob del preset con la variable NANO_DROP_KNOBS que lee el adaptador upstream: este
añade «--knob NOMBRE=false» a la orden de `nano` sin sustituir el preset. Una NANO_DROP_KNOBS heredada se ignora.

Uso: python3 adaptador_nanoattention.py --id ID --tools DIR [--drop-knob NOMBRE] [argumentos de inkling_adapter.py]
"""
from __future__ import annotations

import argparse
import os
import sys


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(add_help=False, allow_abbrev=False)
    parser.add_argument("--id", required=True)
    parser.add_argument("--tools", required=True)
    parser.add_argument("--drop-knob", action="append", default=[])
    args, resto = parser.parse_known_args(argv)
    sys.path.insert(0, args.tools)
    import codegraff_adapter   # el módulo que lee MODEL_ID en tiempo de ejecución
    codegraff_adapter.MODEL_ID = args.id
    os.environ["NANO_DROP_KNOBS"] = ",".join(args.drop_knob)
    import inkling_adapter
    sys.argv = [os.path.join(args.tools, "inkling_adapter.py"), *resto]
    inkling_adapter.main()


if __name__ == "__main__":
    main()
