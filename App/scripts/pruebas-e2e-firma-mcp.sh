#!/bin/bash
#
# pruebas-e2e-firma-mcp.sh — E2E real Swift ↔ Python de la firma v2 de confirmaciones.
#
# Arranca el modelo simulado, deja el arnés en `$BRIDA_TMP` y ejecuta la prueba Swift con
# BRIDA_E2E_JSON definido. Sin ese paso la prueba `dosPasosContraOmpYLaCLIDelPaquete` nunca corre:
# es la que cruza CryptoKit, el servidor MCP real y la CLI `confirmar`.
#
# Uso: App/scripts/pruebas-e2e-firma-mcp.sh [--conservar]
#
set -euo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$(cd "$AQUI/.." && pwd)"
. "$AQUI/rutas-brida.sh"

CONSERVAR=0
[[ "${1:-}" == "--conservar" ]] && CONSERVAR=1

RUN="${BRIDA_TMP}/s104a2-e2e/$(date +%Y%m%d-%H%M%S)-$$"
ARNES="$RUN/arnes.json"
# Un solo scratch por copia de trabajo; se puede cambiar con BRIDA_SCRATCH_UNIDAD.
SCRATCH="${BRIDA_SCRATCH_UNIDAD:-$BRIDA_BUILDS/scratch/S104-A2}/swift"
mkdir -p "$RUN"
PID_ARNES=""

limpiar() {
  if [[ -n "$PID_ARNES" ]] && kill -0 "$PID_ARNES" 2>/dev/null; then
    kill "$PID_ARNES" 2>/dev/null || true
    wait "$PID_ARNES" 2>/dev/null || true
  fi
  if [[ "$CONSERVAR" == 0 ]]; then
    rm -rf "$RUN"
  fi
}
trap limpiar EXIT

# La app en desarrollo encuentra aquí el Python que en producción lleva dentro.
export BRIDA_PYTHON_DESARROLLO="$APP/../backend/python-control"
"$BRIDA_PYTHON_DESARROLLO" -B "$APP/mcp/pruebas/e2e_firma_arnes.py" --base "$RUN/arnes" --salida "$ARNES" &
PID_ARNES=$!

for _ in $(seq 1 100); do
  [[ -f "$ARNES" ]] && break
  if ! kill -0 "$PID_ARNES" 2>/dev/null; then
    echo "el arnés terminó antes de escribir $ARNES" >&2
    exit 1
  fi
  sleep 0.1
done
[[ -f "$ARNES" ]] || { echo "el arnés no escribió $ARNES en 10 s" >&2; exit 1; }

cd "$APP"
echo "Ejecutando el E2E de firma con BRIDA_E2E_JSON=$ARNES"
TMPDIR="$BRIDA_TMP" BRIDA_E2E_JSON="$ARNES" swift test -j 2 \
  --scratch-path "$SCRATCH" --filter dosPasosContraOmpYLaCLIDelPaquete
