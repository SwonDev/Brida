#!/bin/bash
# verificar-contratos.sh — comprueba el registro de contratos entre la app y el servicio.
#
# Falla (exit 1) si un archivo .swift de App/Sources/GestorModelosCore/Contratos no tiene fila en la
# tabla o si la tabla cita un archivo .swift que no existe en ese directorio.
#
# Uso:
#   scripts/verificar-contratos.sh <ruta-del-repo> [--tabla <fichero>]
#
# La ruta del repo es el primer argumento (o la variable BRIDA_REPO). El fichero
# del registro por defecto es ../docs/CONTRATOS.md respecto del script. Exit 2 si faltan
# argumentos o rutas; exit 1 si el registro falla la comprobación.
set -u

REPO=""
TABLE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tabla) TABLE="$2"; shift 2 ;;
    --tabla=*) TABLE="${1#--tabla=}"; shift ;;
    -h|--help)
      echo "uso: $0 <ruta-del-repo> [--tabla <fichero>]" >&2
      exit 2 ;;
    -*) echo "argumento desconocido: $1" >&2; exit 2 ;;
    *) REPO="$1"; shift ;;
  esac
done

REPO="${REPO:-${BRIDA_REPO:-}}"
TABLE="${TABLE:-$(cd "$(dirname "$0")/.." && pwd)/docs/CONTRATOS.md}"

if [[ -z "$REPO" ]]; then
  echo "error: falta la ruta del repo (argumento o BRIDA_REPO)" >&2
  exit 2
fi
if [[ ! -d "$REPO/App/Sources/GestorModelosCore/Contratos" ]]; then
  echo "error: no existe $REPO/App/Sources/GestorModelosCore/Contratos" >&2
  exit 2
fi
if [[ ! -f "$TABLE" ]]; then
  echo "error: no existe $TABLE" >&2
  exit 2
fi

CONTRACTS_DIR="$REPO/App/Sources/GestorModelosCore/Contratos"
fail=0

# 1. Todo .swift de Contratos debe estar citado en la tabla
while IFS= read -r f; do
  base=$(basename "$f")
  if ! grep -qF "$base" "$TABLE"; then
    echo "error: contrato $base sin fila en $(basename "$TABLE")" >&2
    fail=1
  fi
done < <(find "$CONTRACTS_DIR" -maxdepth 1 -name '*.swift' | sort)

# 2. Todo .swift citado por la tabla debe existir
cited=$(grep -oE '[A-Za-z0-9_]+\.swift' "$TABLE" | sort -u)
for base in $cited; do
  if [[ ! -f "$CONTRACTS_DIR/$base" ]]; then
    echo "error: la tabla cita $base, que no existe en Contratos/" >&2
    fail=1
  fi
done

if [[ "$fail" -ne 0 ]]; then
  echo "verificar-contratos: FALLO ($TABLE)" >&2
  exit 1
fi

echo "verificar-contratos: OK ($(find "$CONTRACTS_DIR" -maxdepth 1 -name '*.swift' | wc -l | tr -d ' ') archivos .swift)"
exit 0
