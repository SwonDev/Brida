#!/bin/sh
# test-firma-bundle.sh — firma de dentro afuera sobre un bundle sintético.
#
# Comprueba la secuencia que se aplicaría con una identidad de equipo (en ensayo,
# sin llavero ni identidad) y firma de verdad el bundle ad hoc, que debe
# arrancar. No compila Brida ni toca el HOME real.
set -eu

RAIZ="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)"
. "$RAIZ/scripts/rutas-brida.sh"
. "$RAIZ/scripts/identificador.sh"
. "$RAIZ/scripts/identidad-firma.sh"
. "$RAIZ/scripts/firma-bundle.sh"

mkdir -p "$BRIDA_TMP"
TRABAJO="$(/usr/bin/mktemp -d "$BRIDA_TMP/test-firma-bundle.XXXXXX")"
trap '/bin/rm -rf "$TRABAJO"' EXIT
fallo() { echo "KO: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
compilador_nativo() {
    if [ -n "${BRIDA_DEVELOPER_BIN:-}" ]; then
        "$BRIDA_DEVELOPER_BIN/clang" "$@"
    else
        /usr/bin/clang "$@"
    fi
}

APP="$TRABAJO/Brida Pruebas.app"
APP_ENSAYO="$APP"
FRAMEWORK="$APP/Contents/Frameworks/Sonda.framework"
APPEX="$APP/Contents/PlugIns/BridaWidget.appex"
COMPARTIR="$APP/Contents/PlugIns/BridaCompartir.appex"
BARRA="$APP/Contents/Library/LoginItems/BridaBarra.app"
HELPER="$APP/Contents/Helpers/brida"
HELPER_AUX="$APP/Contents/Helpers/auxiliar"
HELPER_OPERADOR="$APP/Contents/Helpers/gestor-operador"
BUNDLE_ID="com.example.brida.firma-ensayo"

info_plist() { # <archivo> <ejecutable> <identificador>
    mkdir -p "$(dirname -- "$1")"
    /usr/bin/plutil -create xml1 "$1"
    /usr/bin/plutil -insert CFBundleExecutable -string "$2" "$1"
    /usr/bin/plutil -insert CFBundleIdentifier -string "$3" "$1"
}
info_plist "$APP/Contents/Info.plist" Brida "$BUNDLE_ID"
info_plist "$APPEX/Contents/Info.plist" BridaWidget "$BUNDLE_ID.BridaWidget"
info_plist "$COMPARTIR/Contents/Info.plist" BridaCompartir "$BUNDLE_ID.BridaCompartir"
info_plist "$BARRA/Contents/Info.plist" BridaBarra "$BUNDLE_ID.barra"
info_plist "$FRAMEWORK/Versions/A/Resources/Info.plist" Sonda "$BUNDLE_ID.sonda"
ln -s A "$FRAMEWORK/Versions/Current"
ln -s Versions/Current/Sonda "$FRAMEWORK/Sonda"
ln -s Versions/Current/Resources "$FRAMEWORK/Resources"
mkdir -p "$APP/Contents/MacOS" "$APPEX/Contents/MacOS" "$COMPARTIR/Contents/MacOS" "$BARRA/Contents/MacOS" \
    "$APP/Contents/Resources/backend/bin" "$APP/Contents/Resources/Recursos.bundle/Contents/Resources" \
    "$APP/Contents/Helpers"
echo recurso > "$APP/Contents/Resources/Recursos.bundle/Contents/Resources/dato.txt"

echo 'int sonda(void) { return 0; }' > "$TRABAJO/sonda.c"
echo 'int sonda(void); int main(void) { return sonda(); }' > "$TRABAJO/principal.c"
echo 'int main(void) { return 0; }' > "$TRABAJO/solo.c"
compilador_nativo -dynamiclib -install_name '@rpath/Sonda.framework/Versions/A/Sonda' \
    -o "$FRAMEWORK/Versions/A/Sonda" "$TRABAJO/sonda.c"
compilador_nativo -o "$APP/Contents/MacOS/Brida" "$TRABAJO/principal.c" "$FRAMEWORK/Versions/A/Sonda" \
    -Wl,-rpath,@executable_path/../Frameworks
for ejecutable in "$APPEX/Contents/MacOS/BridaWidget" "$COMPARTIR/Contents/MacOS/BridaCompartir" "$BARRA/Contents/MacOS/BridaBarra" \
        "$HELPER" "$HELPER_AUX" "$HELPER_OPERADOR" \
        "$APP/Contents/Resources/backend/bin/auxiliar" "$APP/Contents/Resources/backend/bin/con|barra"; do
    compilador_nativo -o "$ejecutable" "$TRABAJO/solo.c"
done
compilador_nativo -dynamiclib -o "$APPEX/Contents/MacOS/BridaWidget.debug.dylib" "$TRABAJO/sonda.c"
compilador_nativo -dynamiclib -o "$APP/Contents/Resources/backend/extension.so" "$TRABAJO/sonda.c"
# Firma «del proveedor», ad hoc como la que trae GLTFKit2.
/usr/bin/codesign --force --sign - "$FRAMEWORK" 2>/dev/null

huellas() { (cd "$APP" && find . -type f -exec /usr/bin/shasum -a 256 {} + | LC_ALL=C sort); }

# 1. Ensayo por la vía real de empaquetar.sh, con HOME vacío.
ensayar() ( # <firma>; subshell para aislar APP del bundle de prueba
    mkdir -p "$TRABAJO/home"
    APP="$TRABAJO/sin-uso.app"
    export APP
    HOME="$TRABAJO/home" BRIDA_TMP="$TRABAJO/tmp" FIRMA="$1" RANURA= \
        BUNDLE_ID="$BUNDLE_ID" \
        EMPAQUETAR_ENSAYO="$APP_ENSAYO" sh "$RAIZ/empaquetar.sh"
)
ANTES="$(huellas)"
ensayar equipo > "$TRABAJO/equipo.txt" || fallo "el ensayo de equipo falló"
grep '^codesign --force ' "$TRABAJO/equipo.txt" > "$TRABAJO/firmas.txt" || fallo "el ensayo no imprimió firmas"
[ "$(huellas)" = "$ANTES" ] || fallo "el ensayo modificó el bundle"
[ -z "$(ls -A "$TRABAJO/home")" ] || fallo "el ensayo escribió en HOME"
[ -z "$(ls -A "$TRABAJO/tmp")" ] || fallo "el ensayo dejó temporales"
ok "el ensayo no modifica el bundle ni escribe en HOME"

total="$(/usr/bin/wc -l < "$TRABAJO/firmas.txt" | tr -d ' ')"
[ "$total" = 12 ] || fallo "se esperaban 12 firmas y hay $total"
for opcion in '--sign IDENTIDAD-DE-ENSAYO' '--keychain LLAVERO-DE-ENSAYO' '--options runtime' '--timestamp=none'; do
    [ "$(grep -c -- "$opcion" "$TRABAJO/firmas.txt")" = 12 ] || fallo "no todas las firmas llevan «${opcion}»"
done
! grep -q -- '--deep' "$TRABAJO/firmas.txt" || fallo "se firma con --deep"
ok "equipo: 12 firmas, misma identidad, hardened runtime y sin --deep"

linea() { # <sufijo de la ruta firmada> — número de línea en la secuencia
    /usr/bin/awk -v sufijo="$1'" 'substr($0, length($0) - length(sufijo) + 1) == sufijo { print NR }' \
        "$TRABAJO/firmas.txt"
}
for anidado in Frameworks/Sonda.framework backend/bin/auxiliar 'backend/bin/con|barra' backend/extension.so \
        BridaWidget.debug.dylib PlugIns/BridaWidget.appex PlugIns/BridaCompartir.appex LoginItems/BridaBarra.app Helpers/brida Helpers/auxiliar Helpers/gestor-operador; do
    n="$(linea "$anidado")"
    [ -n "$n" ] && [ "$n" -lt 12 ] || fallo "$anidado no se firma antes que la app"
done
[ "$(linea 'Brida Pruebas.app')" = 12 ] || fallo "la app no se firma la última"
[ "$(linea BridaWidget.debug.dylib)" -lt "$(linea PlugIns/BridaWidget.appex)" ] ||
    fallo "la dylib de la extensión se firma después que la extensión"
ok "equipo: de dentro afuera y la app al final"

con_derechos="$(grep -- '--entitlements' "$TRABAJO/firmas.txt" || true)"
[ "$(printf '%s\n' "$con_derechos" | /usr/bin/wc -l | tr -d ' ')" = 4 ] || fallo "entitlements de más o de menos"
linea_app="$(sed -n 12p "$TRABAJO/firmas.txt")"
printf '%s\n' "$linea_app" | grep -Fq -- "--identifier $BUNDLE_ID --requirements " ||
    fallo "la app no lleva su identificador estable"
printf '%s\n' "$linea_app" | grep -q -- '/app.rq --entitlements .*/app.entitlements' ||
    fallo "la app no lleva su requisito y entitlements"
ok "equipo: entitlements solo en la app, sus dos extensiones y la barra"
for helper in brida auxiliar gestor-operador; do
    grep -Fq -- "--identifier $BUNDLE_ID.$helper --requirements " "$TRABAJO/firmas.txt" ||
        fallo "$helper no lleva su identificador estable"
    grep -F -- "--identifier $BUNDLE_ID.$helper --requirements " "$TRABAJO/firmas.txt" |
        grep -Fq '/helper.rq ' || fallo "$helper no lleva su requisito propio"
done
ok "equipo: identificadores y requisitos propios para helpers"


ensayar distribucion > "$TRABAJO/distribucion.txt" || fallo "el ensayo de distribución falló"
grep '^codesign --force ' "$TRABAJO/distribucion.txt" > "$TRABAJO/distribucion-firmas.txt" || fallo "distribución: no imprimió firmas"
for opcion in '--options runtime' '--timestamp '; do
    [ "$(grep -c -- "$opcion" "$TRABAJO/distribucion-firmas.txt")" = 12 ] || fallo "distribución: no todas las firmas llevan «${opcion}»"
done
! grep -q -- '--timestamp=none' "$TRABAJO/distribucion-firmas.txt" || fallo "distribución: una firma va sin sello de tiempo"
identidad_guardar_requisito "$(identidad_esperada_distribucion "$BUNDLE_ID" ABCDE12345)" "$TRABAJO/distribucion.rq"
/usr/bin/csreq -r "$TRABAJO/distribucion.rq" -t > "$TRABAJO/distribucion-requisito.txt" ||
    fallo "distribución: macOS no entiende el requisito"
grep -Fq "$(identidad_esperada_distribucion "$BUNDLE_ID" ABCDE12345)" "$TRABAJO/distribucion-requisito.txt" ||
    fallo "distribución: macOS escribe el requisito de otra forma: $(cat "$TRABAJO/distribucion-requisito.txt")"
ok "distribución: sello de tiempo, hardened runtime y requisito por equipo en las 12 firmas"

for modo in adhoc estable; do
    ensayar "$modo" > "$TRABAJO/$modo.txt" || fallo "el ensayo $modo falló"
    [ "$(grep -c '^codesign --force ' "$TRABAJO/$modo.txt")" = 12 ] || fallo "$modo: faltan firmas"
    ! grep -q -- '--options runtime' "$TRABAJO/$modo.txt" || fallo "$modo: hardened runtime sin Team ID"
    grep -q 'SIN hardened runtime' "$TRABAJO/$modo.txt" || fallo "$modo: no avisa de que va sin runtime"
    ok "$modo: sin hardened runtime y lo dice"
done

# 2. Firma ad hoc de verdad.
FIRMA_CON_IDENTIDAD=0 TEAM_ID="" FIRMA_ENSAYO=0
BUNDLE_ID="$BUNDLE_ID"
WIDGET_ID="$BUNDLE_ID.BridaWidget" SHARE_ID="$BUNDLE_ID.BridaCompartir" BARRA_ID="$BUNDLE_ID.barra"
ENTITLEMENTS="$RAIZ/Brida.entitlements"
WIDGET_ENTITLEMENTS="$RAIZ/Sources/BridaWidget/BridaWidget.entitlements"
SHARE_ENTITLEMENTS="$RAIZ/Sources/BridaCompartir/BridaCompartir.entitlements"
BARRA_ENTITLEMENTS="$RAIZ/BarraBrida/BridaBarra.entitlements"
EMPAQUETAR_TMP="$TRABAJO/firma"
mkdir -p "$EMPAQUETAR_TMP"
PAQUETE_BASE="$TRABAJO/paquete-base.app"
/usr/bin/ditto "$APP" "$PAQUETE_BASE"
firma_bundle "$APP" > "$TRABAJO/real.txt" 2>&1 || { cat "$TRABAJO/real.txt" >&2; fallo "la firma ad hoc falló"; }
grep -q 'verificada en 12 Mach-O (hardened runtime: 0)' "$TRABAJO/real.txt" || fallo "no verificó los 12 Mach-O"
identificador_helper() { /usr/bin/codesign -dv --verbose=2 "$1" 2>&1 | /usr/bin/sed -n 's/^Identifier=//p'; }
for helper in brida auxiliar gestor-operador; do
    case "$helper" in
        brida) ruta_helper="$HELPER" ;;
        auxiliar) ruta_helper="$HELPER_AUX" ;;
        gestor-operador) ruta_helper="$HELPER_OPERADOR" ;;
    esac
    [ "$(identificador_helper "$ruta_helper")" = "$BUNDLE_ID.$helper" ] ||
        fallo "$helper no lleva el identificador estable derivado de su nombre"
done
ok "identificadores ad hoc estables para los tres helpers"
"$APP/Contents/MacOS/Brida" || fallo "la app ad hoc no arranca"
ok "ad hoc: 12 Mach-O re-firmados y la app arranca"

# Permisos realmente firmados: los de cada pieza y ninguno más.
permisos() { /usr/bin/codesign -d --entitlements - --xml "$1" 2>/dev/null | /usr/bin/plutil -convert json -o - - | /usr/bin/jq -cS .; }
GRUPO="group.$BRIDA_IDENTIFICADOR"
[ "$(permisos "$APP")" = '{"com.apple.security.application-groups":["'$GRUPO'"],"com.apple.security.device.audio-input":true}' ] ||
    fallo "la app no conserva el micrófono y el grupo: $(permisos "$APP")"
[ "$(permisos "$COMPARTIR")" = '{"com.apple.security.app-sandbox":true,"com.apple.security.application-groups":["'$GRUPO'"]}' ] ||
    fallo "la extensión de compartir no lleva sandbox y grupo: $(permisos "$COMPARTIR")"
[ "$(permisos "$APPEX")" = '{"com.apple.security.app-sandbox":true}' ] ||
    fallo "el widget cambió de permisos: $(permisos "$APPEX")"
ok "ad hoc: permisos de la app, el widget y la extensión de compartir"
[ "$(TEAM_ID=ABCDE12345 firma_derechos_expandidos "$SHARE_ENTITLEMENTS" con-equipo >/dev/null
    /usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups:0' \
        "$EMPAQUETAR_TMP/con-equipo.entitlements")" = "ABCDE12345.$GRUPO" ] ||
    fallo "con equipo el grupo no lleva su prefijo"
ok "equipo: el App Group lleva el prefijo del equipo"

# 3. Un Mach-O que conserva otra firma hace fallar la verificación.
cp "$EMPAQUETAR_TMP/firmados" "$TRABAJO/firmados.bueno"
grep -v '/Sonda.framework/' "$TRABAJO/firmados.bueno" > "$EMPAQUETAR_TMP/firmados"
if firma_verificar "$APP" > "$TRABAJO/neg.txt" 2>&1; then fallo "acepta un framework sin re-firmar"; fi
grep -q 'Sonda no se firmó en este empaquetado' "$TRABAJO/neg.txt" || fallo "motivo inesperado: $(cat "$TRABAJO/neg.txt")"
ok "rechaza un framework que no se re-firmó"
cp "$TRABAJO/firmados.bueno" "$EMPAQUETAR_TMP/firmados"
/usr/bin/codesign --force --sign - --identifier proveedor "$APP/Contents/Resources/backend/bin/auxiliar" 2>/dev/null
if firma_verificar "$APP" > "$TRABAJO/neg.txt" 2>&1; then fallo "acepta una firma cambiada"; fi
grep -q 'auxiliar cambió después de firmarse' "$TRABAJO/neg.txt" || fallo "motivo inesperado: $(cat "$TRABAJO/neg.txt")"
ok "rechaza un ejecutable re-firmado por otro después"
# 4. El manifiesto de datos no puede quedar en Helpers: codesign lo trata como código anidado.
for ubicacion in Helpers Resources; do
    APP_MANIFIESTO="$TRABAJO/paquete-manifiesto-$ubicacion.app"
    /usr/bin/ditto "$PAQUETE_BASE" "$APP_MANIFIESTO"
    mkdir -p "$APP_MANIFIESTO/Contents/$ubicacion"
    printf '{"fixture":true}\n' > "$APP_MANIFIESTO/Contents/$ubicacion/gestor-operador.manifest.json"
    EMPAQUETAR_TMP="$TRABAJO/firma-manifiesto-$ubicacion"
    mkdir -p "$EMPAQUETAR_TMP"
    if [ "$ubicacion" = Helpers ]; then
        if firma_bundle "$APP_MANIFIESTO" > "$TRABAJO/manifiesto-helpers.log" 2>&1; then
            fallo "la verificación estricta aceptó gestor-operador.manifest.json en Contents/Helpers"
        fi
        grep -Fq 'code object is not signed at all' "$TRABAJO/manifiesto-helpers.log" ||
            fallo "Helpers falló por una causa distinta a un subcomponente sin firma"
        grep -Fq '/Contents/Helpers/gestor-operador.manifest.json' "$TRABAJO/manifiesto-helpers.log" ||
            fallo "la salida no identifica el manifiesto en Helpers"
        ok "Helpers: la verificación estricta rechaza el manifiesto como código anidado"
    else
        firma_bundle "$APP_MANIFIESTO" > "$TRABAJO/manifiesto-resources.log" 2>&1 || {
            cat "$TRABAJO/manifiesto-resources.log" >&2
            fallo "la firma o verificación estricta falló con el manifiesto en Resources"
        }
        /usr/bin/codesign --verify --deep --strict "$APP_MANIFIESTO" ||
            fallo "codesign --verify --deep --strict rechazó el manifiesto sellado en Resources"
        [ -s "$APP_MANIFIESTO/Contents/Resources/gestor-operador.manifest.json" ] ||
            fallo "el manifiesto de Resources no se conservó"
        [ ! -e "$APP_MANIFIESTO/Contents/Helpers/gestor-operador.manifest.json" ] ||
            fallo "quedó una copia del manifiesto en Helpers"
        ok "Resources: la app firma y verifica el manifiesto como recurso"
    fi
done

echo "test-firma-bundle: todo correcto"
