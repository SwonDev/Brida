#!/bin/sh
# test-launchservices-staging.sh — prueba de dar_de_baja_staging con un lsregister falso.
# Uso: App/scripts/test-launchservices-staging.sh
# Escribe solo en una carpeta temporal bajo $BRIDA_TMP (raíz del checkout), nunca en /tmp.
set -eu

AQUI="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
. "$AQUI/rutas-brida.sh"
TMP_BASE="$BRIDA_TMP"
mkdir -p "$TMP_BASE" || { echo "no se puede preparar $TMP_BASE" >&2; exit 2; }
T="$(/usr/bin/mktemp -d "$TMP_BASE/lsreg-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT

LOG="$T/llamadas.log"
cat > "$T/lsregister" <<EOF
#!/bin/sh
echo "\$*" >> "$LOG"
EOF
chmod +x "$T/lsregister"
BRIDA_LSREGISTER="$T/lsregister"
export BRIDA_LSREGISTER
. "$AQUI/launchservices-staging.sh"

fallos=0
comprobar() { # comprobar <descripcion> <condicion-shell...>
    desc="$1"; shift
    if "$@"; then echo "ok: $desc"; else echo "FALLO: $desc"; fallos=$((fallos + 1)); fi
}
dio_de_baja() { grep -qxF -- "-u $1" "$LOG" 2>/dev/null; }
no_dio_de_baja() { ! dio_de_baja "$1"; }

# Caso 1: la app de staging existe dentro de la carpeta; se da de baja la ruta
# explícita y la del .app encontrado dentro de la carpeta (dos llamadas, mismo path).
STAGING="$T/.brida-promocion.AAAAAA"
mkdir -p "$STAGING/Brida Pruebas.app"
dar_de_baja_staging "$STAGING" "$STAGING/Brida Pruebas.app"
comprobar "baja la ruta explícita de staging" dio_de_baja "$STAGING/Brida Pruebas.app"
comprobar "baja el .app que queda dentro de la carpeta" \
    test "$(grep -c -xF -- "-u $STAGING/Brida Pruebas.app" "$LOG")" -ge 2
rm -f "$LOG"

# Caso 2: la app ya se movió a su destino; la carpeta de staging está vacía o no existe.
# La ruta de staging registrada debe darse de baja igualmente.
AUSENTE="$T/.brida-promocion.BBBBBB"
dar_de_baja_staging "$AUSENTE" "$AUSENTE/Brida Pruebas.app"
comprobar "baja la ruta de staging aunque ya no exista" dio_de_baja "$AUSENTE/Brida Pruebas.app"
rm -f "$LOG"

# Caso 3 (regresión del fallo crítico): reproduce el flujo de empaquetar.sh. La app se
# ensambla en el staging, se promueve con mv a la ubicación final y el trap da de baja
# la ruta de staging guardada en APP_STAGING. La app final NUNCA debe darse de baja.
FINAL_DIR="$T/Aplicaciones"
mkdir -p "$FINAL_DIR"
PROMO="$T/.brida-promocion.CCCCCC"
mkdir -p "$PROMO"
APP_FINAL="$FINAL_DIR/Brida Pruebas 6.app"
APP="$PROMO/Brida Pruebas 6.app"
mkdir -p "$APP/Contents"
APP_STAGING="$APP"
mv "$APP" "$APP_FINAL"
APP="$APP_FINAL"
dar_de_baja_staging "$PROMO" "${APP_STAGING:-}"
comprobar "tras promover, da de baja la ruta de staging" dio_de_baja "$PROMO/Brida Pruebas 6.app"
comprobar "tras promover, NUNCA da de baja la app final" no_dio_de_baja "$APP_FINAL"
rm -f "$LOG"

# Caso 4: si alguien pasa la app final como segundo argumento, el helper la ignora.
PROMO2="$T/.brida-promocion.DDDDDD"
mkdir -p "$PROMO2"
dar_de_baja_staging "$PROMO2" "$APP_FINAL"
comprobar "ignora una app fuera de la carpeta de staging" no_dio_de_baja "$APP_FINAL"
rm -f "$LOG"

# Caso 5: sin carpeta de staging no se toca ninguna ruta (evita que /*.app coincida).
dar_de_baja_staging "" "$APP_FINAL"
comprobar "sin carpeta de staging no da de baja nada" test ! -s "$LOG"

if [ "$fallos" -ne 0 ]; then
    echo "FALLOS: $fallos" >&2
    exit 1
fi
echo "todas las comprobaciones pasan"
