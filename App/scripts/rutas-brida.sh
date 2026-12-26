#!/bin/sh
# Rutas configurables para artefactos de desarrollo de Brida.
#
# BRIDA_DATA_ROOT apunta a la carpeta de datos del proyecto; si no se indica, es la raíz
# del checkout. Compilaciones y temporales se quedan en el disco de este Mac: nunca se
# deducen del volumen donde el usuario guarda modelos (que puede ser de red).
# BRIDA_BUILDS y BRIDA_TMP pueden sobrescribir cada destino por separado.
# Se carga con «.» desde scripts con o sin «set -e»: no fija opciones de shell.

_BRIDA_SCRIPT_SOURCE="${BASH_SOURCE:-$0}"
_BRIDA_SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$_BRIDA_SCRIPT_SOURCE")" && pwd -P)"

if [ -z "${BRIDA_PROJECT_ROOT:-}" ]; then
    BRIDA_PROJECT_ROOT="$(CDPATH= cd -- "$_BRIDA_SCRIPT_DIR/../.." && pwd -P)"
fi
BRIDA_REPO_ROOT="${BRIDA_REPO_ROOT:-$BRIDA_PROJECT_ROOT}"

BRIDA_DATA_ROOT="${BRIDA_DATA_ROOT:-$BRIDA_REPO_ROOT}"

case "$BRIDA_DATA_ROOT" in
    /)
        echo "error: BRIDA_DATA_ROOT no puede ser la raíz del sistema." >&2
        return 2 2>/dev/null || exit 2
        ;;
    /*) ;;
    *)
        echo "error: BRIDA_DATA_ROOT debe ser una ruta absoluta: $BRIDA_DATA_ROOT" >&2
        return 2 2>/dev/null || exit 2
        ;;
esac

BRIDA_BUILDS="${BRIDA_BUILDS:-${BRIDA_DATA_ROOT%/}/builds}"
BRIDA_TMP="${BRIDA_TMP:-${BRIDA_DATA_ROOT%/}/tmp}"
case "$BRIDA_BUILDS" in
    /)
        echo "error: $BRIDA_BUILDS no puede ser la raíz del sistema." >&2
        return 2 2>/dev/null || exit 2
        ;;
    /*) ;;
    *)
        echo "error: BRIDA_BUILDS debe ser una ruta absoluta: $BRIDA_BUILDS" >&2
        return 2 2>/dev/null || exit 2
        ;;
esac
case "$BRIDA_TMP" in
    /)
        echo "error: $BRIDA_TMP no puede ser la raíz del sistema." >&2
        return 2 2>/dev/null || exit 2
        ;;
    /*) ;;
    *)
        echo "error: BRIDA_TMP debe ser una ruta absoluta: $BRIDA_TMP" >&2
        return 2 2>/dev/null || exit 2
        ;;
esac

export BRIDA_PROJECT_ROOT BRIDA_REPO_ROOT BRIDA_DATA_ROOT BRIDA_BUILDS BRIDA_TMP
unset _BRIDA_SCRIPT_SOURCE _BRIDA_SCRIPT_DIR
