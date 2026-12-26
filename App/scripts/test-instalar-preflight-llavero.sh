#!/bin/bash
# Prueba acotada de la configuración de espera de instalar.sh.
# Solo invoca --ayuda: no empaqueta, instala ni consulta ningún llavero.
# Las raíces salen del helper común (rutas-brida.sh), nunca compuestas a mano:
# respeta un BRIDA_DATA_ROOT/BRIDA_TMP exportados y, si no, los deduce del checkout.
. "$(cd "$(dirname "$0")" && pwd -P)/rutas-brida.sh"
INSTALLER="$(cd "$(dirname "$0")" && pwd -P)/instalar.sh"
TASK_TMP="${BRIDA_TMP:?rutas-brida.sh debe definir BRIDA_TMP}"
mkdir -p "$TASK_TMP/prueba-configuracion"

comprobar_ayuda() {
    nombre="$1"
    valor="$2"
    esperado="$3"
    salida="$TASK_TMP/prueba-configuracion/$nombre.txt"
    codigo=0
    TIEMPO_PRECOMPROBACION_LLVAVERO="$valor" \
        BRIDA_TMP="$TASK_TMP/prueba-configuracion" \
        BRIDA_DATA_ROOT="$BRIDA_DATA_ROOT" \
        TMPDIR="$TASK_TMP/prueba-configuracion" \
        "$INSTALLER" --ayuda >"$salida" 2>&1 || codigo=$?
    if [ "$codigo" -ne "$esperado" ]; then
        echo "FALLO: $nombre terminó con $codigo; se esperaba $esperado." >&2
        /bin/cat "$salida" >&2
        return 1
    fi
    return 0
}

comprobar_ayuda defecto "" 0 || exit 1
/usr/bin/grep -Fq 'TIEMPO_PRECOMPROBACION_LLVAVERO (120 s, de 1 a 600)' \
    "$TASK_TMP/prueba-configuracion/defecto.txt" || {
    echo "FALLO: la ayuda no anuncia el valor predeterminado de 120 s." >&2
    exit 1
}
comprobar_ayuda minimo 1 0 || exit 1
comprobar_ayuda maximo 600 0 || exit 1
comprobar_ayuda cero 0 2 || exit 1
comprobar_ayuda sobre_limite 601 2 || exit 1
comprobar_ayuda no_numerico abc 2 || exit 1

/usr/bin/grep -Fq 'BRIDA_PRECOMPROBACION_LLVAVERO_CON_UI=1' "$INSTALLER" || {
    echo "FALLO: el instalador no habilita la lectura interactiva." >&2
    exit 1
}
/usr/bin/grep -Fq 'timeout "$TIEMPO_LIMITE_PRECOMPROBACION_LLVAVERO"' "$INSTALLER" || {
    echo "FALLO: el timeout externo no deja margen para finalizar el proceso." >&2
    exit 1
}
/usr/bin/grep -Fq 'TIEMPO_LIMITE_PRECOMPROBACION_LLVAVERO=$((TIEMPO_PRECOMPROBACION_LLVAVERO + 5))' "$INSTALLER" || {
    echo "FALLO: el límite externo no supera el plazo de espera de la consulta." >&2
    exit 1
}

echo "OK: 6 configuraciones de espera y contrato de preflight comprobados."
