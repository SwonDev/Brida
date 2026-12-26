#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PYTHON=$(command -v python3.12 || true)
if [ -z "$PYTHON" ]; then
    printf '%s\n' 'Error: se necesita Python 3.12 para generar el SBOM.' >&2
    exit 2
fi

exec "$PYTHON" -B "$SCRIPT_DIR/sbom.py" "$@"
