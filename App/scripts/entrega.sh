#!/bin/sh
# entrega.sh — convierte una Brida.app ya empaquetada en los archivos de una publicación.
#
#   entrega.sh crear --app <Brida.app> --salida <carpeta vacía>
#       Brida-<versión>.zip   lo que descarga el actualizador
#       Brida-<versión>.dmg   lo que descarga una persona
#       Brida-<versión>.cdx.json   inventario de componentes
#   entrega.sh sellar --salida <carpeta> --clave-privada <archivo> --anterior <zip o app> | --primera
#       SHA256SUMS y la firma «.sig» del zip, que es la que exige el actualizador. Con --anterior
#       comprueba que la última versión publicada aceptará esta; --primera dice que no hay ninguna
#   entrega.sh comprobar --salida <carpeta>
#
# Entre crear y sellar se notariza el dmg (notarizar.sh): grapar el ticket cambia el
# archivo y con él su suma. Todo ocurre en local: ni sube nada ni usa ninguna cuenta.
set -eu

AQUI="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
fallo() { echo "error: $*" >&2; exit 2; }

ORDEN="${1:-}"
[ $# -gt 0 ] && shift
APP="" SALIDA="" CLAVE_PRIVADA="" ANTERIOR="" PRIMERA=0
while [ $# -gt 0 ]; do
    if [ "$1" = --primera ]; then PRIMERA=1; shift; continue; fi
    [ $# -ge 2 ] || fallo "falta el valor de $1"
    case "$1" in
        --app) APP="$2" ;;
        --salida) SALIDA="$2" ;;
        --clave-privada) CLAVE_PRIVADA="$2" ;;
        --anterior) ANTERIOR="$2" ;;
        *) fallo "opción desconocida: $1" ;;
    esac
    shift 2
done
[ -n "$SALIDA" ] || fallo "indica --salida"

TRABAJO="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/brida-entrega.XXXXXX")"
# macOS no monta una imagen dentro de otro volumen: el montaje va en el temporal del sistema aunque TMPDIR esté en un disco externo.
MONTAJE="$(/usr/bin/mktemp -d "$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)brida-montaje.XXXXXX")"
MONTADO=""
limpiar() {
    [ -z "$MONTADO" ] || /usr/bin/hdiutil detach "$MONTADO" -quiet || true
    /bin/rmdir "$MONTAJE" 2>/dev/null || true
    /bin/rm -rf "$TRABAJO"
}
trap limpiar EXIT
trap 'exit 130' INT TERM HUP

dato() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }
firma_clave() { /usr/bin/xcrun swift "$AQUI/firma-publicacion.swift" "$@"; }
unico() { # <extensión> — el único archivo de la entrega con esa extensión
    set -- "$SALIDA"/Brida-*."$1"
    [ $# -eq 1 ] && [ -f "$1" ] || fallo "en $SALIDA tiene que haber un solo Brida-*.${1##*.}"
    printf '%s\n' "$1"
}

app_valida() { # <app> — lo mínimo para publicarla
    [ -f "$1/Contents/Info.plist" ] || fallo "$1 no es una aplicación"
    /usr/bin/codesign --verify --deep --strict "$1" || fallo "la firma de $1 no es válida"
    for recurso in LICENSE NOTICE LICENCIAS-DE-TERCEROS.txt sbom.cdx.json; do
        [ -s "$1/Contents/Resources/$recurso" ] || fallo "a $1 le falta $recurso"
    done
    [ -n "$(dato "$1" BridaPublicacionesRepositorio)" ] ||
        fallo "$1 no sabe de qué repositorio sale: empaquétala con BRIDA_PUBLICACION_REPOSITORIO"
    [ -n "$(dato "$1" BridaPublicacionesClavePublica)" ] ||
        fallo "$1 no podría comprobar sus actualizaciones: empaquétala con BRIDA_PUBLICACION_CLAVE"
    [ -z "$(dato "$1" BridaPruebaActualizacion)" ] || [ "${BRIDA_ENTREGA_DE_PRUEBA:-0}" = 1 ] ||
        fallo "$1 busca sus versiones en un servidor de pruebas: no se puede publicar"
    version="$(dato "$1" CFBundleShortVersionString)"
    for idioma in es en zh-Hans; do
        novedades="$1/Contents/Resources/Novedades/$idioma.md"
        [ "$(/usr/bin/head -1 "$novedades" 2>/dev/null)" = "# $version" ] ||
            fallo "las novedades en «${idioma}» no son las de la ${version}: actualiza App/novedades/$idioma.md"
        [ "$(/usr/bin/grep -c '[^[:space:]]' "$novedades")" -gt 1 ] || fallo "las novedades en «${idioma}» están vacías"
    done
}

# pasa_a_developer_id <anterior> <nueva> — el único cambio de certificado que acepta el actualizador
# (`PromotorVersionBrida.continuidad`): del propio del proyecto a un Developer ID de Apple. Al revés, nunca.
pasa_a_developer_id() {
    ! /usr/bin/codesign --verify -R '=anchor apple generic' "$1" 2>/dev/null || return 1
    /usr/bin/codesign --verify -R "=identifier \"$(dato "$1" CFBundleIdentifier)\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" \
        "$2" 2>/dev/null || return 1
    echo "AVISO: esta versión estrena certificado: macOS volverá a pedir una vez los permisos que cada persona dio a Brida"
}

# aceptada_por_anterior <app nueva> — repite lo que exigirá el actualizador de la última versión publicada:
# misma app, versión mayor, firmada con la clave que lleva la anterior y, si aquella tenía certificado, el mismo
# o el paso a Developer ID. Si algo falla, quien ya tiene Brida se quedaría sin actualizaciones.
aceptada_por_anterior() {
    anterior="$ANTERIOR"
    case "$anterior" in
        *.zip) /usr/bin/ditto -x -k "$anterior" "$TRABAJO/anterior" || fallo "no se puede leer $anterior"
               anterior="$TRABAJO/anterior/Brida.app" ;;
    esac
    [ -f "$anterior/Contents/Info.plist" ] || fallo "$ANTERIOR no es una versión anterior de Brida"
    [ "$(dato "$1" CFBundleIdentifier)" = "$(dato "$anterior" CFBundleIdentifier)" ] ||
        fallo "la versión anterior tiene otro identificador: sus copias rechazarían esta"
    [ "$(dato "$1" BridaPublicacionesClavePublica)" = "$(dato "$anterior" BridaPublicacionesClavePublica)" ] ||
        fallo "la versión anterior lleva otra clave pública: sus copias rechazarían esta"
    /usr/bin/python3 -I -c '
import sys
def orden(texto):
    base, _, sufijo = texto.partition("-")
    numeros = [int(n) for n in base.split(".")]
    return numeros + [0] * (6 - len(numeros)), not sufijo, sufijo
sys.exit(orden(sys.argv[1]) <= orden(sys.argv[2]))' \
        "$(dato "$1" CFBundleShortVersionString)" "$(dato "$anterior" CFBundleShortVersionString)" ||
        fallo "la versión no es mayor que la anterior: sus copias no la ofrecerían"
    requisito="$(/usr/bin/codesign -d -r- "$anterior" 2>/dev/null | /usr/bin/sed -n 's/^#* *designated => //p')"
    case "$requisito" in
        '') fallo "no se puede leer la firma de la versión anterior" ;;
        cdhash*)
            /usr/bin/codesign --verify -R "=$requisito" "$1" 2>/dev/null ||
                echo "AVISO: la versión anterior va sin certificado: macOS volverá a pedir a cada persona los permisos que dio a Brida" ;;
        *)  /usr/bin/codesign --verify -R "=$requisito" "$1" 2>/dev/null || pasa_a_developer_id "$anterior" "$1" ||
            fallo "la versión anterior está firmada con otro certificado: sus copias rechazarían esta" ;;
    esac
}

# sin_datos_personales — la guarda solo existe en el repositorio de quien publica; no va en el código público.
sin_datos_personales() {
    guarda="$AQUI/../../entrega/scripts/guardia-paquete.py"
    [ ! -f "$guarda" ] || /usr/bin/python3 -I -B "$guarda" "$SALIDA" || fallo "la entrega lleva datos personales"
}

crear() {
    [ -n "$APP" ] || fallo "indica --app"
    app_valida "$APP"
    /usr/bin/python3 -I -B "$AQUI/licencias.py" verificar-app "$APP" || fallo "$APP lleva algo sin su licencia"
    [ ! -e "$SALIDA" ] || [ -z "$(ls -A "$SALIDA")" ] || fallo "$SALIDA no está vacía"
    mkdir -p "$SALIDA"
    version="$(dato "$APP" CFBundleShortVersionString)"
    printf '%s' "$version" | LC_ALL=C /usr/bin/grep -Eqx '[0-9]{1,9}(\.[0-9]{1,9}){0,5}(-[0-9A-Za-z.-]+)?' ||
        fallo "la versión «${version}» no la entendería el actualizador"
    base="$SALIDA/Brida-$version"

    mkdir "$TRABAJO/volumen"
    /usr/bin/ditto "$APP" "$TRABAJO/volumen/Brida.app"
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$TRABAJO/volumen/Brida.app" "$base.zip"
    ln -s /Applications "$TRABAJO/volumen/Applications"
    /usr/bin/hdiutil create -quiet -volname "Brida $version" -srcfolder "$TRABAJO/volumen" \
        -fs APFS -format ULFO "$base.dmg"
    # El dmg lleva la misma identidad que la app que contiene, salvo la del proyecto: su clave no está en la cuenta y en un
    # dmg no aporta nada, porque macOS no la conoce.
    autoridad="$(/usr/bin/codesign -dvv "$APP" 2>&1 | /usr/bin/sed -n 's/^Authority=//p' | /usr/bin/head -1)"
    [ "$(dato "$APP" BridaIdentidadFirma:tipo)" != proyecto ] || autoridad=proyecto
    case "$autoridad" in
        'Developer ID Application: '*) /usr/bin/codesign --sign "$autoridad" --timestamp "$base.dmg" ;;
        ''|proyecto) /usr/bin/codesign --sign - "$base.dmg" ;;
        *) /usr/bin/codesign --sign "$autoridad" --timestamp=none "$base.dmg" ;;
    esac
    cp "$APP/Contents/Resources/sbom.cdx.json" "$base.cdx.json"
    case "$autoridad" in
        'Developer ID Application: '*) echo "==> Falta notarizar $base.dmg antes de sellar" ;;
        *) echo "AVISO: sin Developer ID, macOS bloqueará la primera apertura de la app descargada" ;;
    esac
    [ -n "$autoridad" ] || echo "AVISO: sin certificado, cada versión hará que macOS vuelva a pedir los permisos: publica con FIRMA=proyecto"
    echo "==> Creados en $SALIDA: $(ls "$SALIDA" | tr '\n' ' ')"
}

# clave_de_zip — clave pública que lleva dentro la app del zip.
clave_de_zip() {
    [ -d "$TRABAJO/zip" ] || /usr/bin/ditto -x -k "$(unico zip)" "$TRABAJO/zip"
    dato "$TRABAJO/zip/Brida.app" BridaPublicacionesClavePublica
}

sellar() {
    zip="$(unico zip)"
    publica="$(clave_de_zip)"
    rm -f "$zip.sig"
    [ -n "$publica" ] || fallo "la app no lleva clave pública: empaquétala con BRIDA_PUBLICACION_CLAVE"
    [ -n "$CLAVE_PRIVADA" ] || fallo "la app solo acepta actualizaciones firmadas: indica --clave-privada"
    [ "$(firma_clave publica "$CLAVE_PRIVADA")" = "$publica" ] ||
        fallo "esa clave privada no es la pareja de la clave pública que lleva la app"
    if [ -n "$ANTERIOR" ]; then
        aceptada_por_anterior "$TRABAJO/zip/Brida.app"
    elif [ "$PRIMERA" -eq 0 ]; then
        fallo "indica --anterior <zip de la última versión publicada>, o --primera si no hay ninguna"
    fi
    sin_datos_personales
    firma_clave firmar "$CLAVE_PRIVADA" "$zip" > "$TRABAJO/firma"
    cp "$TRABAJO/firma" "$zip.sig"
    (cd "$SALIDA" && rm -f SHA256SUMS && /usr/bin/shasum -a 256 Brida-*) > "$TRABAJO/sumas"
    cp "$TRABAJO/sumas" "$SALIDA/SHA256SUMS"
    comprobar_archivos
}

comprobar() {
    sin_datos_personales
    comprobar_archivos
}

comprobar_archivos() {
    zip="$(unico zip)" dmg="$(unico dmg)"
    (cd "$SALIDA" && /usr/bin/shasum -a 256 --check --status SHA256SUMS) || fallo "alguna suma no coincide"
    for archivo in "$SALIDA"/Brida-*; do
        /usr/bin/awk -v nombre="${archivo##*/}" '{ sub(/^[^ ]+ [ *]/, "") } $0 == nombre { esta = 1 } END { exit !esta }' \
            "$SALIDA/SHA256SUMS" || fallo "${archivo##*/} no está en SHA256SUMS"
    done
    publica="$(clave_de_zip)"
    app_valida "$TRABAJO/zip/Brida.app"
    [ -f "$zip.sig" ] || fallo "falta ${zip##*/}.sig y la app rechazaría la actualización"
    firma_clave comprobar "$publica" "$zip" "$zip.sig"
    /usr/bin/codesign --verify --strict "$dmg" || fallo "la firma del dmg no es válida"
    /usr/bin/hdiutil attach "$dmg" -quiet -readonly -nobrowse -noautoopen -mountpoint "$MONTAJE" ||
        fallo "no se puede montar $dmg"
    MONTADO="$MONTAJE"
    app_valida "$MONTADO/Brida.app"
    [ "$(readlink "$MONTADO/Applications")" = /Applications ] || fallo "al dmg le falta el acceso a Aplicaciones"
    huella_app() { /usr/bin/codesign -dvvv "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'; }
    [ "$(huella_app "$MONTADO/Brida.app")" = "$(huella_app "$TRABAJO/zip/Brida.app")" ] ||
        fallo "el zip y el dmg llevan aplicaciones distintas"
    /usr/bin/hdiutil detach "$MONTADO" -quiet && MONTADO=""
    echo "==> Entrega correcta: $(ls "$SALIDA" | tr '\n' ' ')"
}

case "$ORDEN" in
    crear|sellar|comprobar) "$ORDEN" ;;
    *) fallo "uso: entrega.sh crear|sellar|comprobar --salida <carpeta> …" ;;
esac
