#!/bin/bash
# test-llavero-aislado.sh — ningún guion de prueba usa un llavero del usuario.
#
#   scripts/test-llavero-aislado.sh             todas las comprobaciones
#   scripts/test-llavero-aislado.sh --guiones   solo la lectura de los guiones
#                                               (la ejecuta la suite de Swift)
#
# Se ejecuta confinado (llavero-prueba.sh): ni siquiera un fallo de lo que
# comprueba puede abrir un diálogo del llavero.
set -u

APP="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)"
FALLOS=0
ok() { echo "OK    $*"; }
ko() { echo "FALLO $*" >&2; FALLOS=$((FALLOS + 1)); }

# usos_de_llavero_real <guion>… — imprime «archivo:línea: motivo» por cada orden
# que llegaría a un llavero del usuario sin haber pedido permiso antes.
# Las órdenes partidas con «\» se leen enteras y los comentarios no cuentan.
usos_de_llavero_real() {
    /usr/bin/awk '
        function motivo(o) {
            if (o ~ /Library\/Keychains|login\.keychain|brida-firma\.keychain/) return "nombra un llavero del usuario"
            if (o ~ /(^|[ \/(])security["\x27]? +[a-z]+-/) return "llama a security fuera de llavero-prueba.sh"
            if (o ~ /codesign/ && o ~ /(--sign|-s)[ =]/ && o !~ /(--sign|-s)[ =]["\x27]?-["\x27]?( |$)/ &&
                o !~ /--keychain "\$LLAVERO_(PRUEBA|EQUIPO)"/) return "firma con una identidad ajena a la prueba"
            if ((o ~ /(^|[ ;(])(ba)?sh +"?[^ ]*empaquetar\.sh/ || o ~ /(^|[ ;(])[A-Z_]+=[^ ]+ .*empaquetar\.sh/) &&
                o !~ /(^|[ ;(])echo / &&
                o !~ /FIRMA=adhoc|EMPAQUETAR_(VALIDAR|ENSAYO)=|HOME="\$(_base|TRABAJO|TMP)\//)
                return "empaqueta con la identidad real"
            return ""
        }
        FNR == 1 { permiso = 0; orden = "" }
        /^[ \t]*#/ { next }
        {
            if (orden == "") inicio = FNR
            orden = orden $0
            if (sub(/\\$/, " ", orden)) next
            if (orden ~ /^[ \t]*llavero_real_exigir_permiso$/) permiso = 1
            m = permiso ? "" : motivo(orden)
            if (m != "") printf "%s:%d: %s\n", FILENAME, inicio, m
            orden = ""
        }' "$@"
}

# Los guiones del producto (instalar.sh, firma-bundle.sh, entrega.sh, certificado-proyecto.sh) no son pruebas:
# reciben el llavero de quien los llama. Este archivo y llavero-prueba.sh son la defensa.
guiones_de_prueba() {
    local carpeta carpetas=()
    # El árbol publicado no lleva la carpeta de capturas.
    for carpeta in scripts Tests capturas; do
        [ -d "$APP/$carpeta" ] && carpetas+=("$APP/$carpeta")
    done
    /usr/bin/find "${carpetas[@]}" -name '*.sh' -type f \
        ! -name instalar.sh ! -name firma-bundle.sh ! -name identidad-firma.sh ! -name entrega.sh \
        ! -name certificado-proyecto.sh ! -name llavero-prueba.sh ! -name test-llavero-aislado.sh -print0
}

comprobar_guiones() {
    local usos confinar casa primera
    usos="$(guiones_de_prueba | while IFS= read -r -d '' guion; do usos_de_llavero_real "$guion"; done)"
    if [ -z "$usos" ]; then
        ok "ningún guion de prueba usa un llavero del usuario sin permiso"
    else
        ko "hay guiones de prueba que usan un llavero del usuario:"
        printf '%s\n' "$usos" >&2
    fi
    # La batería del instalador ejecuta también código del producto que busca en
    # Inicio de sesión: tiene que confinarse y cambiar HOME antes de usarlo.
    confinar="$(/usr/bin/grep -n 'llavero_prueba_confinar "\$0"' "$APP/scripts/probar-instalar.sh" | cut -d: -f1)"
    casa="$(/usr/bin/grep -n '^llavero_prueba_aislar_casa ' "$APP/scripts/probar-instalar.sh" | cut -d: -f1)"
    primera="$(/usr/bin/grep -nE '^(crear_app|ejecutar|llavero_prueba_crear) ' "$APP/scripts/probar-instalar.sh" | head -1 | cut -d: -f1)"
    if [ -n "$confinar" ] && [ -n "$casa" ] && [ "$confinar" -lt "$casa" ] && [ "$casa" -lt "$primera" ]; then
        ok "probar-instalar.sh se confina y cambia HOME antes del primer caso"
    else
        ko "probar-instalar.sh no se confina o no cambia HOME antes del primer caso"
    fi
}

if [ "${1:-}" = "--guiones" ]; then
    comprobar_guiones
    exit $((FALLOS > 0))
fi

. "$APP/scripts/llavero-prueba.sh"
llavero_prueba_confinar "$0" "$@"
. "$APP/scripts/rutas-brida.sh"
. "$APP/scripts/identidad-firma.sh"
mkdir -p "$BRIDA_TMP"
TRABAJO="$(/usr/bin/mktemp -d "$BRIDA_TMP/test-llavero.XXXXXX")" || exit 2
export TMPDIR="$TRABAJO"
trap 'llavero_prueba_borrar; /bin/rm -rf "$TRABAJO"' EXIT

comprobar_guiones

# 1. El lector detecta cada forma de volver a un llavero real.
detecta() { # <descripción> <guion de ejemplo>
    printf '%s\n' "$2" > "$TRABAJO/ejemplo.sh"
    [ -n "$(usos_de_llavero_real "$TRABAJO/ejemplo.sh")" ] && ok "detecta $1" || ko "no detecta $1"
}
admite() {
    printf '%s\n' "$2" > "$TRABAJO/ejemplo.sh"
    [ -z "$(usos_de_llavero_real "$TRABAJO/ejemplo.sh")" ] && ok "admite $1" || ko "rechaza $1"
}
detecta "el llavero de firma" 'LLAVERO="$HOME/Library/Keychains/brida-firma.keychain-db"'
detecta "el llavero de inicio" 'x="$(/usr/bin/security find-identity -v "$CASA/login.keychain-db")"'
detecta "una consulta a la lista de búsqueda" '/usr/bin/security find-identity -v -p codesigning'
detecta "una firma con «Brida local»" 'codesign --force --sign "Brida local" "$APP"'
detecta "una firma partida en líneas" 'codesign --force \
    --sign "$IDENTIDAD" --keychain "$OTRO" "$APP"'
detecta "un empaquetado estable" 'RANURA=3 FIRMA=estable ./empaquetar.sh'
detecta "un empaquetado con la firma por omisión" 'sh "$RAIZ/empaquetar.sh" >/dev/null'
detecta "un permiso pedido después de firmar" 'codesign --sign "Brida local" x
llavero_real_exigir_permiso'
admite "la firma ad hoc" 'codesign --force --sign - --identifier x "$APP"'
admite "el llavero temporal" 'codesign --sign "$IDENTIDAD_PRUEBA" --keychain "$LLAVERO_PRUEBA" "$APP"'
admite "un uso con permiso previo" 'llavero_real_exigir_permiso
RANURA=3 FIRMA=estable ./empaquetar.sh'

# 2. Los pasos siguientes usan una casa vacía.
llavero_prueba_aislar_casa "$TRABAJO/casa"

# 3. Confinado, el llavero del usuario no se puede leer aunque se nombre.
eval "llaveros=~$(/usr/bin/id -un)/Library/Keychains"
if /bin/ls "$llaveros" >/dev/null 2>&1; then
    ko "los llaveros del usuario se pueden leer dentro de la prueba"
else
    ok "los llaveros del usuario no se pueden leer dentro de la prueba"
fi

# 4. El llavero temporal firma sin tocar la configuración del usuario.
preferencias() {
    eval "/usr/bin/stat -f '%m %z %i' ~$(/usr/bin/id -un)/Library/Preferences/com.apple.security.plist" 2>&1
    /usr/bin/security list-keychains -d user
    /usr/bin/security default-keychain -d user 2>&1
}
antes="$(preferencias)"
if llavero_prueba_crear "$TRABAJO"; then
    ok "crea una identidad temporal y firma con ella"
else
    ko "no se pudo crear la identidad temporal"
fi
[ "$(preferencias)" = "$antes" ] && ok "no cambia la lista de búsqueda ni el llavero predeterminado" \
    || ko "cambió la configuración de llaveros"
llavero_prueba_borrar
[ ! -e "$LLAVERO_PRUEBA" ] && ok "el llavero temporal se borra" || ko "quedó el llavero temporal"

if [ "$FALLOS" -eq 0 ]; then
    echo "test-llavero-aislado: todo correcto"
    exit 0
fi
echo "test-llavero-aislado: $FALLOS fallos" >&2
exit 1
