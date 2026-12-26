#!/bin/bash
# llavero-prueba.sh — firma en las pruebas sin llegar nunca a un llavero del usuario.
#
# Se carga con «.», después de identidad-firma.sh si se va a firmar. Un guion de
# prueba usa estas tres defensas:
#   · llavero_prueba_confinar: el guion y todos sus hijos se ejecutan en un
#     sandbox que no puede leer ~/Library/Keychains. Sin leerlo, ni `codesign` ni
#     `security` pueden pedir que se desbloquee o se autorice una clave.
#   · llavero_prueba_aislar_casa: HOME pasa a ser una carpeta de la prueba.
#   · llavero_prueba_crear: identidad autofirmada en un llavero propio, que se
#     pasa siempre con --keychain. No entra en la lista de búsqueda del usuario ni
#     cambia su llavero predeterminado.
# Las pruebas que necesitan la identidad real (TCC solo conserva los permisos con
# ella) empiezan por llavero_real_exigir_permiso.

IDENTIDAD_PRUEBA="Brida prueba temporal"
LLAVERO_PRUEBA=""
HOJA_PRUEBA=""

# llavero_prueba_confinar <guion> [argumentos…] — vuelve a ejecutar el guion
# dentro del sandbox. Solo regresa cuando los llaveros del usuario ya no se
# pueden leer; si no lo consigue, termina con 2.
llavero_prueba_confinar() {
    local casa llaveros
    # La carpeta real sale de la cuenta, no de HOME, que puede venir ya aislado.
    eval "casa=~$(/usr/bin/id -un)"
    llaveros="$(CDPATH= cd -- "$casa/Library" 2>/dev/null && pwd -P)/Keychains"
    /bin/ls "$llaveros" >/dev/null 2>&1 || return 0
    if [ "${BRIDA_PRUEBA_CONFINADA:-0}" = 1 ]; then
        echo "error: los llaveros del usuario siguen siendo legibles; no se ejecuta la prueba." >&2
        exit 2
    fi
    export BRIDA_PRUEBA_CONFINADA=1
    # /bin/ps es setuid y un proceso confinado no puede lanzarlo sin la excepción.
    exec /usr/bin/sandbox-exec -D "LLAVEROS=$llaveros" -p '(version 1)
        (allow default)
        (allow process-exec (literal "/bin/ps") (with no-sandbox))
        (deny file-read* file-write* (subpath (param "LLAVEROS")))' /bin/bash "$@"
}

# llavero_prueba_aislar_casa <carpeta> — HOME propio para la prueba y sus hijos.
llavero_prueba_aislar_casa() {
    mkdir -p "$1/Library/Preferences" || return 1
    export HOME="$1" CFFIXED_USER_HOME="$1"
}

# llavero_prueba_crear <carpeta> — crea el llavero y fija LLAVERO_PRUEBA y
# HOJA_PRUEBA. Quien lo crea lo borra al salir con llavero_prueba_borrar.
llavero_prueba_crear() {
    local carpeta="$1/llavero" clave
    mkdir -p "$carpeta" && chmod 700 "$carpeta" || return 1
    clave="$(/usr/bin/openssl rand -hex 16)" || return 1
    LLAVERO_PRUEBA="$carpeta/firma.keychain-db"
    cat > "$carpeta/certificado.cnf" <<CNF
[req]
distinguished_name = nombre
x509_extensions = firma
prompt = no
[nombre]
CN = $IDENTIDAD_PRUEBA
[firma]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -config "$carpeta/certificado.cnf" \
        -keyout "$carpeta/clave.pem" -out "$carpeta/certificado.pem" 2>/dev/null &&
        /usr/bin/openssl pkcs12 -export -inkey "$carpeta/clave.pem" -in "$carpeta/certificado.pem" \
            -passout "pass:$clave" -out "$carpeta/identidad.p12" &&
        /usr/bin/security create-keychain -p "$clave" "$LLAVERO_PRUEBA" &&
        /usr/bin/security set-keychain-settings "$LLAVERO_PRUEBA" &&
        /usr/bin/security unlock-keychain -p "$clave" "$LLAVERO_PRUEBA" &&
        /usr/bin/security import "$carpeta/identidad.p12" -k "$LLAVERO_PRUEBA" -P "$clave" \
            -T /usr/bin/codesign >/dev/null &&
        /usr/bin/security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$clave" \
            "$LLAVERO_PRUEBA" >/dev/null || return 1
    /bin/rm -f "$carpeta/clave.pem" "$carpeta/identidad.p12"
    HOJA_PRUEBA="$(identidad_hoja "$IDENTIDAD_PRUEBA" "$LLAVERO_PRUEBA")"
    [ -n "$HOJA_PRUEBA" ]
}

llavero_prueba_borrar() {
    [ -f "$LLAVERO_PRUEBA" ] || return 0
    /usr/bin/security delete-keychain "$LLAVERO_PRUEBA"
}

# llavero_prueba_identidad_equipo <llavero> — SHA-1 y Team ID de la primera
# identidad «Apple Development» de ese llavero, separados por un espacio.
llavero_prueba_identidad_equipo() {
    local candidata equipo
    for candidata in $(/usr/bin/security find-identity -v -p codesigning "$1" |
            /usr/bin/sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Apple Development: .*"$/\1/p'); do
        equipo="$(identidad_team_id "$candidata" "$1")" || continue
        if identidad_equipo_valido "$equipo"; then
            printf '%s %s\n' "$candidata" "$equipo"
            return 0
        fi
    done
    return 1
}

# llavero_real_exigir_permiso — corta el guion que firma con la identidad real si
# nadie lo ha pedido expresamente.
llavero_real_exigir_permiso() {
    [ "${BRIDA_PERMITIR_LLAVERO_REAL:-0}" = 1 ] && return 0
    echo "error: $(basename -- "$0") firma con tu llavero real y macOS puede pedirte la contraseña." >&2
    echo "       Si estás delante para responder, repite con BRIDA_PERMITIR_LLAVERO_REAL=1." >&2
    exit 2
}
