#!/bin/sh
# firma-bundle.sh — firma un .app de dentro afuera, siempre con la misma identidad.
#
# Se carga con «.» desde empaquetar.sh, después de identidad-firma.sh. Firma
# primero cada Mach-O suelto y cada bundle anidado, del más profundo al menos
# profundo, y la app al final. Nunca usa --deep para firmar. Después comprueba
# que no queda ningún Mach-O con la firma de su proveedor.
#
# El hardened runtime solo se activa con un Team ID real: sin él, la validación
# de bibliotecas rechaza cargar los frameworks propios («different Team IDs»),
# aunque estén firmados con la misma identidad que la app.
#
# Variables que lee:
#   FIRMA_CON_IDENTIDAD  1 con certificado; 0 para firma ad hoc
#   IDENTIDAD, IDENTIDAD_VISIBLE, LLAVERO, HOJA_IDENTIDAD  (solo con certificado)
#   FIRMA                con «distribucion», sello de tiempo de Apple y requisito por equipo
#   TEAM_ID              Team ID de la identidad; vacío o «not set» sin equipo
#   BUNDLE_ID, WIDGET_ID, SHARE_ID, BARRA_ID
#   ENTITLEMENTS, WIDGET_ENTITLEMENTS, SHARE_ENTITLEMENTS, BARRA_ENTITLEMENTS
#   EMPAQUETAR_TMP       directorio de trabajo para requisitos y manifiesto
#   FIRMA_ENSAYO         1 imprime la secuencia de codesign sin ejecutarla

# firma_codesign <argumentos…> — ejecuta codesign o, en un ensayo, lo imprime.
firma_codesign() {
    if [ "${FIRMA_ENSAYO:-0}" != 1 ]; then
        /usr/bin/codesign "$@"
        return
    fi
    printf 'codesign'
    for _firma_argumento in "$@"; do
        case "$_firma_argumento" in
            *[!A-Za-z0-9_./=:+-]*|'')
                printf " '%s'" "$(printf '%s' "$_firma_argumento" | /usr/bin/sed "s/'/'\\\\''/g")" ;;
            *) printf ' %s' "$_firma_argumento" ;;
        esac
    done
    printf '\n'
}

# firma_ruta_real <archivo> — ruta física, sin enlaces en sus directorios
# (Versions/Current y Versions/A de un framework son el mismo archivo).
firma_ruta_real() {
    printf '%s/%s\n' "$(CDPATH= cd -P -- "$(dirname -- "$1")" && pwd -P)" "$(basename -- "$1")"
}

# firma_machos <directorio> — todos los Mach-O que contiene, por su contenido y
# no por su nombre o permisos. El separador es un carácter de control para que
# ningún nombre de archivo pueda ocultar un binario.
firma_machos() {
    _firma_separador="$(printf '\001')"
    find "$1" -type f -exec /usr/bin/file -N -F "$_firma_separador" {} + |
        /usr/bin/awk -F"$_firma_separador" '$2 ~ /Mach-O/ && $1 !~ / \(for architecture [^)]*\)$/ { print $1 }'
}

# firma_principal <bundle> — ejecutable principal de un bundle, o nada si no
# contiene código (bundles de recursos, libro de Ayuda).
firma_principal() {
    _firma_nombre=""
    for _firma_plist in "$1/Contents/Info.plist" "$1/Versions/Current/Resources/Info.plist" \
            "$1/Resources/Info.plist" "$1/Info.plist"; do
        [ -f "$_firma_plist" ] || continue
        _firma_nombre="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$_firma_plist" 2>/dev/null || true)"
        break
    done
    if [ -z "$_firma_nombre" ]; then
        _firma_nombre="$(basename -- "$1")"
        _firma_nombre="${_firma_nombre%.*}"
    fi
    for _firma_candidato in "$1/Contents/MacOS/$_firma_nombre" "$1/Versions/Current/$_firma_nombre" \
            "$1/$_firma_nombre"; do
        if [ -f "$_firma_candidato" ]; then
            printf '%s\n' "$_firma_candidato"
            return 0
        fi
    done
}

# firma_objetivos <app> — código anidado que hay que firmar antes que la app,
# del más profundo al menos profundo: cada bundle con ejecutable y cada Mach-O
# que no sea el ejecutable principal de uno de ellos (ni el de la app).
firma_objetivos() {
    _firma_bundles="$EMPAQUETAR_TMP/firma-bundles"
    _firma_principales="$EMPAQUETAR_TMP/firma-principales"
    : > "$_firma_bundles"
    firma_ruta_real "$(firma_principal "$1")" > "$_firma_principales"
    find "$1" -mindepth 1 -type d \( -name '*.framework' -o -name '*.app' -o -name '*.appex' \
            -o -name '*.xpc' -o -name '*.bundle' -o -name '*.plugin' \) -print |
        while IFS= read -r _firma_dir; do
            _firma_ejecutable="$(firma_principal "$_firma_dir")"
            [ -n "$_firma_ejecutable" ] || continue
            printf '%s\n' "$_firma_dir" >> "$_firma_bundles"
            firma_ruta_real "$_firma_ejecutable" >> "$_firma_principales"
        done
    {
        cat "$_firma_bundles"
        firma_machos "$1" | while IFS= read -r _firma_macho; do
            /usr/bin/grep -Fqx -- "$(firma_ruta_real "$_firma_macho")" "$_firma_principales" ||
                printf '%s\n' "$_firma_macho"
        done
    } | /usr/bin/awk -F/ '{ printf "%d %s\n", NF, $0 }' | LC_ALL=C sort -k1,1nr -k2 | cut -d' ' -f2-
}

# firma_cdhash <ruta> — huella del código firmado.
firma_cdhash() {
    /usr/bin/codesign -d --verbose=4 "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'
}

# firma_derechos_expandidos <entitlements> <nombre> — copia con el prefijo de
# equipo y el identificador resueltos. codesign no expande $(TeamIdentifierPrefix) como hace Xcode, y
# macOS exige «<equipo>.<grupo>» en un App Group; sin equipo queda el grupo solo.
firma_derechos_expandidos() {
    _firma_prefijo=""
    if identidad_equipo_valido "${TEAM_ID:-}"; then
        _firma_prefijo="$TEAM_ID."
    fi
    /usr/bin/sed -e "s/\$(TeamIdentifierPrefix)/$_firma_prefijo/g" -e "s/\$(BridaIdentificador)/$BRIDA_IDENTIFICADOR/g" \
        "$1" > "$EMPAQUETAR_TMP/$2.entitlements" || return 1
    printf '%s\n' "$EMPAQUETAR_TMP/$2.entitlements"
}

# firma_elemento <app> <ruta> — firma un elemento y lo anota en el manifiesto.
firma_elemento() {
    _firma_app="$1"
    _firma_ruta="$2"
    set -- --force --sign - --timestamp=none
    if [ "$FIRMA_CON_IDENTIDAD" -eq 1 ]; then
        _firma_sello=--timestamp=none
        [ "${FIRMA:-}" != distribucion ] || _firma_sello=--timestamp
        set -- --force --sign "$IDENTIDAD" --keychain "$LLAVERO" "$_firma_sello"
    fi
    if identidad_equipo_valido "${TEAM_ID:-}"; then
        set -- "$@" --options runtime
    fi
    _firma_identificador=""
    _firma_derechos=""
    case "$_firma_ruta" in
        "$_firma_app")
            _firma_identificador="$BUNDLE_ID"; _firma_requisito=app; _firma_derechos="$ENTITLEMENTS" ;;
        "$_firma_app/Contents/PlugIns/BridaWidget.appex")
            _firma_identificador="$WIDGET_ID"; _firma_requisito=widget; _firma_derechos="$WIDGET_ENTITLEMENTS" ;;
        "$_firma_app/Contents/PlugIns/BridaCompartir.appex")
            _firma_identificador="$SHARE_ID"; _firma_requisito=compartir; _firma_derechos="$SHARE_ENTITLEMENTS" ;;
        "$_firma_app/Contents/Resources/herramientas/Acceso almacenamiento.app")
            _firma_identificador="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$_firma_ruta/Contents/Info.plist")"
            _firma_requisito=acceso ;;
        "$_firma_app/Contents/Library/LoginItems/BridaBarra.app")
            _firma_identificador="$BARRA_ID"; _firma_requisito=barra; _firma_derechos="$BARRA_ENTITLEMENTS" ;;
        "$_firma_app/Contents/Helpers/"*)
            # El identificador de un Mach-O auxiliar se deriva del bundle y su nombre,
            # nunca del hash que añade el enlazador de Rust.
            if [ -f "$_firma_ruta" ] && [ ! -d "$_firma_ruta" ]; then
                _firma_nombre="${_firma_ruta##*/}"
                _firma_identificador="$BUNDLE_ID.$_firma_nombre"
                _firma_requisito=helper
            fi ;;
    esac
    if [ -n "$_firma_identificador" ]; then
        set -- "$@" --identifier "$_firma_identificador"
        # Requisito designado explícito: es lo que TCC compara entre compilaciones.
        if [ "$FIRMA_CON_IDENTIDAD" -eq 1 ]; then
            if [ "${FIRMA:-}" = distribucion ]; then
                _firma_designado="$(identidad_esperada_distribucion "$_firma_identificador" "$TEAM_ID")"
            else
                _firma_designado="$(identidad_esperada "$_firma_identificador" "$HOJA_IDENTIDAD")"
            fi
            identidad_guardar_requisito "$_firma_designado" \
                "$EMPAQUETAR_TMP/$_firma_requisito.rq" || return 1
            set -- "$@" --requirements "$EMPAQUETAR_TMP/$_firma_requisito.rq"
        fi
    fi
    if [ -n "$_firma_derechos" ]; then
        _firma_derechos="$(firma_derechos_expandidos "$_firma_derechos" "$_firma_requisito")" || return 1
        set -- "$@" --entitlements "$_firma_derechos"
    fi
    firma_codesign "$@" "$_firma_ruta" || return 1
    firma_codesign --verify --strict "$_firma_ruta" || return 1

    _firma_firmado="$_firma_ruta"
    if [ -d "$_firma_ruta" ]; then
        _firma_firmado="$(firma_principal "$_firma_ruta")"
    fi
    _firma_huella=ensayo
    if [ "${FIRMA_ENSAYO:-0}" != 1 ]; then
        _firma_huella="$(firma_cdhash "$_firma_firmado")"
    fi
    printf '%s %s\n' "$_firma_huella" "$(firma_ruta_real "$_firma_firmado")" >> "$EMPAQUETAR_TMP/firmados"
}

# firma_verificar <app> — vuelve a recorrer el bundle: cada Mach-O tiene que
# haberse firmado en esta pasada (la firma del proveedor puede ser ad hoc y
# pasar por propia) y llevar la identidad y el endurecimiento de la app. En un
# ensayo solo comprueba que la secuencia impresa cubre todos los Mach-O.
firma_verificar() {
    firma_machos "$1" > "$EMPAQUETAR_TMP/machos"
    if [ ! -s "$EMPAQUETAR_TMP/machos" ]; then
        echo "error: no se encontró ningún Mach-O en $1; no se puede verificar la firma." >&2
        return 1
    fi
    _firma_equipo="not set"
    _firma_runtime_previsto=0
    if identidad_equipo_valido "${TEAM_ID:-}"; then
        _firma_equipo="$TEAM_ID"
        _firma_runtime_previsto=1
    fi
    while IFS= read -r _firma_macho; do
        _firma_huella="$(/usr/bin/awk -v ruta="$(firma_ruta_real "$_firma_macho")" \
            'substr($0, index($0, " ") + 1) == ruta { print $1; exit }' "$EMPAQUETAR_TMP/firmados")"
        if [ -z "$_firma_huella" ]; then
            echo "error: $_firma_macho no se firmó en este empaquetado; conserva la firma de su proveedor." >&2
            return 1
        fi
        [ "${FIRMA_ENSAYO:-0}" != 1 ] || continue
        if [ "$(firma_cdhash "$_firma_macho")" != "$_firma_huella" ]; then
            echo "error: $_firma_macho cambió después de firmarse." >&2
            return 1
        fi
        _firma_detalle="$(/usr/bin/codesign -d --verbose=4 "$_firma_macho" 2>&1)"
        if [ "$(printf '%s\n' "$_firma_detalle" | /usr/bin/sed -n 's/^TeamIdentifier=//p')" != "$_firma_equipo" ]; then
            echo "error: $_firma_macho no lleva el TeamIdentifier «${_firma_equipo}» de la app." >&2
            return 1
        fi
        if [ "$FIRMA_CON_IDENTIDAD" -eq 1 ]; then
            if ! /usr/bin/codesign --verify -R "=certificate leaf = H\"$HOJA_IDENTIDAD\"" "$_firma_macho"; then
                echo "error: $_firma_macho no está firmado con el certificado de la app." >&2
                return 1
            fi
        elif ! printf '%s\n' "$_firma_detalle" | /usr/bin/grep -qx 'Signature=adhoc'; then
            echo "error: $_firma_macho no quedó firmado ad hoc como la app." >&2
            return 1
        fi
        _firma_banderas="$(printf '%s\n' "$_firma_detalle" |
            /usr/bin/sed -n 's/^CodeDirectory .* flags=\(0x[0-9a-f]*\).*/\1/p')"
        if [ -z "$_firma_banderas" ] ||
                [ $(( (_firma_banderas & 0x10000) != 0 )) -ne "$_firma_runtime_previsto" ]; then
            echo "error: $_firma_macho tiene flags=${_firma_banderas:-desconocidas}; hardened runtime previsto: $_firma_runtime_previsto." >&2
            return 1
        fi
    done < "$EMPAQUETAR_TMP/machos"
    _firma_total="$(/usr/bin/wc -l < "$EMPAQUETAR_TMP/machos" | /usr/bin/tr -d ' ')"
    if [ "${FIRMA_ENSAYO:-0}" = 1 ]; then
        echo "==> Ensayo: la secuencia cubre $_firma_total Mach-O (hardened runtime: $_firma_runtime_previsto); no se ha firmado nada"
    else
        echo "==> Firma de dentro afuera verificada en $_firma_total Mach-O (hardened runtime: $_firma_runtime_previsto)"
    fi
}

# firma_bundle <app> — firma y verifica el bundle completo.
firma_bundle() {
    for _firma_necesario in "$ENTITLEMENTS" "$WIDGET_ENTITLEMENTS" "$SHARE_ENTITLEMENTS" "$BARRA_ENTITLEMENTS"; do
        if [ ! -f "$_firma_necesario" ]; then
            echo "error: falta el archivo de entitlements $_firma_necesario" >&2
            return 1
        fi
    done
    if identidad_equipo_valido "${TEAM_ID:-}"; then
        echo "==> Firmando de dentro afuera con ${IDENTIDAD_VISIBLE} (hardened runtime)"
    elif [ "$FIRMA_CON_IDENTIDAD" -eq 1 ]; then
        echo "==> Firmando de dentro afuera con ${IDENTIDAD_VISIBLE}, SIN hardened runtime:"
        echo "    la identidad no tiene Team ID y la validación de bibliotecas rechazaría los frameworks."
    else
        echo "==> Firmando de dentro afuera ad hoc (macOS pedirá los permisos otra vez), SIN hardened runtime:"
        echo "    sin Team ID la validación de bibliotecas rechazaría los frameworks y la app no arrancaría."
    fi
    : > "$EMPAQUETAR_TMP/firmados"
    firma_objetivos "$1" > "$EMPAQUETAR_TMP/objetivos" || return 1
    while IFS= read -r _firma_objetivo; do
        firma_elemento "$1" "$_firma_objetivo" || return 1
    done < "$EMPAQUETAR_TMP/objetivos"
    if [ "${FIRMA_ENSAYO:-0}" != 1 ] && [ -d "$1/Contents/Resources/backend" ]; then
        /usr/bin/python3 -I -B "$ROOT/scripts/sello_servicios.py" "$1" || return 1
    fi
    firma_elemento "$1" "$1" || return 1
    firma_codesign --verify --deep --strict "$1" || return 1
    firma_verificar "$1"
}
