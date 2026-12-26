#!/bin/sh
# certificado-proyecto.sh — certificado propio con el que se publica Brida sin cuenta de Apple.
#
#   certificado-proyecto.sh crear <carpeta nueva>      lo crea, una sola vez
#   certificado-proyecto.sh comprobar <carpeta>        dice con qué huella firma
#
# macOS ata los permisos que da la persona al certificado y al identificador de la app. Con firma ad hoc no hay
# certificado y cada versión es, para macOS, otra app: hay que volver a dar accesibilidad, micrófono y grabación de
# pantalla. Con este, que no cuesta nada ni lo emite nadie, todas las versiones son la misma. No quita el aviso de la
# primera apertura: eso solo lo hace la notarización de Apple.
#
# La carpeta guarda la clave privada en un llavero aparte, que nunca entra en la lista de llaveros de la cuenta, y su
# contraseña en un archivo que solo puede leer quien publica. Se carga con «.» desde empaquetar.sh.
# Sale tal cual en la firma de cada copia publicada, y `guardia-paquete.py` lo da por público: no nombra a nadie.
CERTIFICADO_NOMBRE="Brida (proyecto)"

certificado_error() { echo "error: $*" >&2; return 1; }

# certificado_abrir <carpeta> — deja listo su llavero y fija LLAVERO e IDENTIDAD (la huella SHA-1 del certificado).
certificado_abrir() {
    LLAVERO="$1/firma.keychain-db"
    [ -f "$LLAVERO" ] && [ -f "$1/contrasena" ] || { certificado_error "en $1 no hay un certificado del proyecto"; return 1; }
    [ "$(/usr/bin/stat -f '%Lp' "$1/contrasena")" = 600 ] ||
        { certificado_error "la contraseña de $1 la puede leer otra cuenta; pon sus permisos en 600"; return 1; }
    printf 'unlock-keychain -p "%s" "%s"\n' "$(cat "$1/contrasena")" "$LLAVERO" | /usr/bin/security -i >/dev/null 2>&1 ||
        { certificado_error "no se pudo abrir $LLAVERO"; return 1; }
    IDENTIDAD="$(/usr/bin/security find-certificate -c "$CERTIFICADO_NOMBRE" -Z "$LLAVERO" 2>/dev/null |
        /usr/bin/sed -n 's/^SHA-1 hash: //p' | /usr/bin/head -1)"
    [ -n "$IDENTIDAD" ] || { certificado_error "$LLAVERO no tiene el certificado del proyecto"; return 1; }
}

certificado_crear() {
    [ ! -e "$1" ] || { certificado_error "ya existe $1; no se sobrescribe un certificado"; return 1; }
    # Dentro de un repositorio, un «git add» publicaría la clave.
    _cert_padre="$(/usr/bin/dirname -- "$1")"
    while [ ! -d "$_cert_padre" ]; do _cert_padre="$(/usr/bin/dirname -- "$_cert_padre")"; done
    _cert_padre="$(CDPATH= cd -- "$_cert_padre" && pwd -P)" || return 1
    while [ "$_cert_padre" != / ]; do
        [ ! -e "$_cert_padre/.git" ] || { certificado_error "$1 queda dentro del repositorio $_cert_padre; elige otra carpeta"; return 1; }
        _cert_padre="$(/usr/bin/dirname -- "$_cert_padre")"
    done
    (umask 077 && mkdir -p "$1") || return 1
    _cert_dir="$(CDPATH= cd -- "$1" && pwd -P)"
    _cert_clave="$(/usr/bin/openssl rand -hex 24)" || return 1
    (umask 077 && printf '%s' "$_cert_clave" > "$_cert_dir/contrasena")
    cat > "$_cert_dir/certificado.cnf" <<CNF
[req]
distinguished_name = nombre
x509_extensions = firma
prompt = no
[nombre]
CN = $CERTIFICADO_NOMBRE
[firma]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
    # Caduca en treinta años: codesign no firma con uno caducado, y con otro distinto se perderían los permisos.
    (umask 077 && /usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 10950 -config "$_cert_dir/certificado.cnf" \
            -keyout "$_cert_dir/clave.pem" -out "$_cert_dir/certificado.pem" 2>/dev/null &&
        /usr/bin/openssl pkcs12 -export -inkey "$_cert_dir/clave.pem" -in "$_cert_dir/certificado.pem" \
            -passout "file:$_cert_dir/contrasena" -out "$_cert_dir/identidad.p12") ||
        { /bin/rm -rf "$_cert_dir"; certificado_error "no se pudo crear el certificado"; return 1; }
    printf '%s\n' "create-keychain -p \"$_cert_clave\" \"$_cert_dir/firma.keychain-db\"" \
        "set-keychain-settings \"$_cert_dir/firma.keychain-db\"" \
        "unlock-keychain -p \"$_cert_clave\" \"$_cert_dir/firma.keychain-db\"" \
        "import \"$_cert_dir/identidad.p12\" -k \"$_cert_dir/firma.keychain-db\" -P \"$_cert_clave\" -T /usr/bin/codesign" \
        "set-key-partition-list -S apple-tool:,apple:,codesign: -s -k \"$_cert_clave\" \"$_cert_dir/firma.keychain-db\"" |
        /usr/bin/security -i >/dev/null 2>&1
    /bin/rm -f "$_cert_dir/clave.pem" "$_cert_dir/identidad.p12" "$_cert_dir/certificado.cnf"
    certificado_abrir "$_cert_dir"
}

case "${0##*/}" in
    certificado-proyecto.sh)
        set -eu
        [ $# -eq 2 ] || { certificado_error "uso: certificado-proyecto.sh crear|comprobar <carpeta>" || exit 2; }
        case "$1" in
            crear)
                certificado_crear "$2"
                echo "Certificado creado en $2"
                echo "Guarda una copia de la carpeta entera en un lugar seguro: con otro, macOS volvería a pedir los permisos a todos." ;;
            comprobar) certificado_abrir "$2" ;;
            *) certificado_error "orden desconocida: $1" || exit 2 ;;
        esac
        echo "Huella SHA-1: $IDENTIDAD" ;;
esac
