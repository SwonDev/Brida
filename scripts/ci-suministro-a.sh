#!/bin/sh
# Interfaz local estable para los pasos de CI que verifican la cadena de suministro.
set -eu
RAIZ=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
RUST="$RAIZ/backend/rust"
cd "$RAIZ"
exec cargo run --quiet --manifest-path "$RUST/Cargo.toml" -p brida-suministro --locked -- "$@"
