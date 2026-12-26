#!/bin/sh
# notarizar.sh — envía una app o un dmg al servicio de notarización de Apple y grapa el ticket.
#
#   notarizar.sh <Brida.app | Brida-x.y.z.dmg> --perfil <nombre> --enviar-a-apple
#
# Es el único guion del proyecto que manda algo fuera con una cuenta. No hace nada sin
# las dos opciones: el perfil lo crea la persona una vez (PUBLICAR.md) y las credenciales
# se quedan en su llavero; este guion solo conoce el nombre.
set -eu

fallo() { echo "error: $*" >&2; exit 2; }
OBJETO="" PERFIL="" CONFIRMADO=0
while [ $# -gt 0 ]; do
    case "$1" in
        --perfil) [ $# -ge 2 ] || fallo "falta el nombre del perfil"; PERFIL="$2"; shift ;;
        --enviar-a-apple) CONFIRMADO=1 ;;
        -*) fallo "opción desconocida: $1" ;;
        *) [ -z "$OBJETO" ] || fallo "solo se notariza un archivo cada vez"; OBJETO="$1" ;;
    esac
    shift
done
[ -e "$OBJETO" ] || fallo "indica una app o un dmg que exista"
[ -n "$PERFIL" ] || fallo "indica --perfil: sin él no se envía nada"
[ "$CONFIRMADO" = 1 ] || fallo "añade --enviar-a-apple para confirmar que quieres subir $OBJETO a Apple"

# Apple rechaza estas tres cosas tras minutos de espera; aquí se ven al momento.
detalle="$(codesign -dvv "$OBJETO" 2>&1)" || fallo "$OBJETO no está firmado"
printf '%s\n' "$detalle" | grep -q '^Authority=Developer ID Application: ' ||
    fallo "$OBJETO no está firmado con Developer ID (FIRMA=distribucion)"
printf '%s\n' "$detalle" | grep -q '^Timestamp=' || fallo "la firma de $OBJETO no lleva sello de tiempo"
case "$OBJETO" in
    *.app|*.app/)
        printf '%s\n' "$detalle" | grep -q '^CodeDirectory .*flags=.*runtime' ||
            fallo "$OBJETO no lleva hardened runtime" ;;
    *.dmg) ;;
    *) fallo "solo se notarizan .app y .dmg" ;;
esac

TRABAJO="$(mktemp -d "${TMPDIR:-/tmp}/brida-notarizar.XXXXXX")"
trap 'rm -rf "$TRABAJO"' EXIT
ENVIO="$OBJETO"
case "$OBJETO" in
    *.app|*.app/)
        ENVIO="$TRABAJO/Brida.zip"
        ditto -c -k --sequesterRsrc --keepParent "$OBJETO" "$ENVIO" ;;
esac

xcrun notarytool submit "$ENVIO" --keychain-profile "$PERFIL" --wait --output-format json > "$TRABAJO/respuesta.json" || {
    cat "$TRABAJO/respuesta.json" >&2
    fallo "el envío a Apple falló"
}
estado="$(plutil -extract status raw -o - "$TRABAJO/respuesta.json" 2>/dev/null || true)"
envio="$(plutil -extract id raw -o - "$TRABAJO/respuesta.json" 2>/dev/null || true)"
if [ "$estado" != Accepted ]; then
    echo "Apple respondió «${estado:-sin estado}». Motivos:" >&2
    [ -z "$envio" ] || xcrun notarytool log "$envio" --keychain-profile "$PERFIL" >&2 || true
    fallo "$OBJETO no quedó notarizado"
fi
xcrun stapler staple "$OBJETO"
xcrun stapler validate "$OBJETO"
echo "==> Notarizado y grapado: $OBJETO"
