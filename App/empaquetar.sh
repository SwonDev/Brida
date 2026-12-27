#!/bin/sh
#
# empaquetar.sh — construye Brida.app (bundle ID dev.swon.brida, o el de BUNDLE_ID)
#
# Compila con el scratch de su árbol (BRIDA_BUILDS/scratch/<hash>) y deja el
# bundle en BRIDA_BUILDS; ensambla el .app
# (Info.plist + PkgInfo) y firma ad-hoc por
# defecto. FIRMA=estable requiere la identidad local Brida local e incrusta un
# requisito designado explícito (identificador + hoja del certificado), que es
# lo que TCC compara entre compilaciones. FIRMA=equipo firma con el certificado
# Apple Development del equipo BRIDA_EQUIPO desde el llavero de inicio de sesión
# (sin esa variable, el equipo de la Brida instalada o el primero disponible),
# con el mismo tipo de requisito; su Team ID hace que la partición del llavero
# sea `teamid:` y no cambie entre compilaciones, así macOS no vuelve a pedir la
# contraseña. FIRMA=distribucion elige el equipo igual, pero firma con su
# Developer ID Application y sello de tiempo, que es lo que admite la notarización
# (PUBLICAR.md). FIRMA=proyecto firma con el certificado propio del proyecto que hay en
# BRIDA_CERTIFICADO_PROYECTO=<carpeta> (scripts/certificado-proyecto.sh): es como se publica sin cuenta de
# Apple, y macOS conserva los permisos de una versión a otra. La identidad usada queda en `BridaIdentidadFirma` del Info.plist,
# sellada por la firma: la app y su backend se fían de esa y de ninguna otra. El bundle de pruebas
# (….pruebas) exige siempre la identidad estable: con
# firma ad hoc macOS pediría el acceso al volumen en cada compilación.
# Todo el código del bundle se firma de dentro afuera con la misma identidad
# (scripts/firma-bundle.sh); el hardened runtime solo se activa cuando esa
# identidad tiene Team ID. EMPAQUETAR_ENSAYO=<app> imprime la secuencia de
# codesign para ese FIRMA sin ejecutarla.
# BRIDA_PUBLICACION_REPOSITORIO=<propietario/repositorio> y BRIDA_PUBLICACION_CLAVE=<clave
# pública Ed25519 en base64> le dicen a la app dónde buscar sus versiones nuevas. Sin ellas
# es una compilación local y Ajustes lo explica.
# BRIDA_FIRMA_SECRETOS=<archivo> dice de dónde leer BRIDA_FIRMA_KEYCHAIN_PASSWORD si el
# llavero no la tiene: un archivo tuyo, con permisos 0600 y que no sea un enlace.
# BRIDA_PRUEBA_SERVIDOR=<http://127.0.0.1:puerto> y BRIDA_PRUEBA_REPOSO=<segundos> hacen una copia que busca sus
# versiones en ese servidor: solo para probar el actualizador. entrega.sh no deja publicarla.
# No publica.
#

set -eu

# Permite desactivar el sandbox interno de SwiftPM en entornos que ya aíslan el
# proceso exterior. El valor predeterminado conserva el comportamiento normal.
BRIDA_SWIFT_DISABLE_SANDBOX="${BRIDA_SWIFT_DISABLE_SANDBOX:-0}"
case "$BRIDA_SWIFT_DISABLE_SANDBOX" in
    0|1) ;;
    *) echo "error: BRIDA_SWIFT_DISABLE_SANDBOX solo admite 0 o 1" >&2; exit 2 ;;
esac
BRIDA_SWIFT_OFFLINE="${BRIDA_SWIFT_OFFLINE:-0}"
case "$BRIDA_SWIFT_OFFLINE" in
    0|1) ;;
    *) echo "error: BRIDA_SWIFT_OFFLINE solo admite 0 o 1" >&2; exit 2 ;;
esac

brida_swift_build() {
    case "$BRIDA_SWIFT_DISABLE_SANDBOX" in
        1) set -- "$@" --disable-sandbox --disable-keychain ;;
    esac
    if [ "$BRIDA_SWIFT_OFFLINE" = 1 ]; then
        set -- "$@" --skip-update --only-use-versions-from-resolved-file \
            --disable-prefetching --disable-netrc
        if [ "$BRIDA_SWIFT_DISABLE_SANDBOX" != 1 ]; then
            set -- "$@" --disable-keychain
        fi
    fi
    if [ -n "${BRIDA_SWIFT_CACHE_PATH:-}" ]; then
        set -- "$@" --cache-path "$BRIDA_SWIFT_CACHE_PATH"
    fi
    if [ -n "${BRIDA_SWIFT_CONFIG_PATH:-}" ]; then
        set -- "$@" --config-path "$BRIDA_SWIFT_CONFIG_PATH"
    fi
    if [ -n "${BRIDA_SWIFT_SECURITY_PATH:-}" ]; then
        set -- "$@" --security-path "$BRIDA_SWIFT_SECURITY_PATH"
    fi
    if [ "$BRIDA_SWIFT_DISABLE_SANDBOX" = 1 ]; then
        if [ -n "${BRIDA_DEVELOPER_BIN:-}" ]; then
            brida_developer_tool swift build "$@"
        else
            swift build "$@"
        fi
    else
        swift build "$@"
    fi
}

brida_developer_tool() {
    herramienta="$1"
    shift
    if [ -n "${BRIDA_DEVELOPER_BIN:-}" ]; then
        case "$BRIDA_DEVELOPER_BIN" in
            /*) ;;
            *) echo "error: BRIDA_DEVELOPER_BIN debe ser una ruta absoluta" >&2; return 2 ;;
        esac
        if [ ! -x "$BRIDA_DEVELOPER_BIN/$herramienta" ]; then
            echo "error: no existe $herramienta en BRIDA_DEVELOPER_BIN" >&2
            return 127
        fi
        "$BRIDA_DEVELOPER_BIN/$herramienta" "$@"
    else
        command "$herramienta" "$@"
    fi
}

brida_swiftc() {
    if [ -n "${BRIDA_DEVELOPER_BIN:-}" ]; then
        brida_developer_tool swiftc "$@"
    else
        /usr/bin/xcrun swiftc "$@"
    fi
}

brida_lipo() {
    if [ -n "${BRIDA_DEVELOPER_BIN:-}" ]; then
        brida_developer_tool lipo "$@"
    else
        /usr/bin/lipo "$@"
    fi
}

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
BRIDA_APP_ROOT="${BRIDA_APP_ROOT:-$ROOT}"
BRIDA_PROJECT_ROOT="${BRIDA_PROJECT_ROOT:-$(CDPATH= cd -- "$ROOT/.." && pwd -P)}"
. "$ROOT/scripts/rutas-brida.sh"
# Ranuras: `RANURA=<n>` empaqueta esa ranura; `RANURA=auto` elige la primera
# libre. Sin RANURA, exige un BUNDLE_ID explícito.
. "$ROOT/scripts/identificador.sh"
. "$ROOT/scripts/ranuras.sh"
if [ -z "${RANURA:-}" ] && [ -z "${BUNDLE_ID:-}" ]; then
    echo "error: especifica RANURA o BUNDLE_ID; se rechaza el destino predeterminado." >&2
    exit 2
fi

# Comprobar el backend antes de compilar para fallar cerrado y rápido si falta.
BACKEND_ORIGEN="${BRIDA_BACKEND_ORIGEN:-$ROOT/../backend}"
if [ ! -d "$BACKEND_ORIGEN/gestor_modelos" ] && [ -z "${BRIDA_BACKEND_ORIGEN:-}" ]; then
    BACKEND_ORIGEN="${BRIDA_APP_ROOT%/}/../backend"
fi
if [ ! -d "$BACKEND_ORIGEN/gestor_modelos" ] || [ ! -x "$BACKEND_ORIGEN/bin/modelos-control" ]; then
    echo "error: falta el backend en $BACKEND_ORIGEN (se espera gestor_modelos/ y bin/modelos-control ejecutables)" >&2
    exit 1
fi
if [ ! -f "$ROOT/scripts/identidad-firma.sh" ]; then
    echo "error: falta scripts/identidad-firma.sh; empaquetar.sh necesita" >&2
    echo "       ese módulo (define el requisito designado estable)." >&2
    exit 2
fi
. "$ROOT/scripts/identidad-firma.sh"
if [ ! -f "$ROOT/scripts/firma-bundle.sh" ]; then
    echo "error: falta scripts/firma-bundle.sh; empaquetar.sh necesita" >&2
    echo "       ese módulo (firma el bundle de dentro afuera)." >&2
    exit 2
fi
. "$ROOT/scripts/firma-bundle.sh"
. "$ROOT/scripts/launchservices-staging.sh"
RANURA_ELEGIDA=""
if [ -n "${RANURA:-}" ]; then
    if [ "$RANURA" = "auto" ]; then
        # Toma la primera ranura libre con su candado propio; se libera al salir.
        ranura_asignar || exit 3
        RANURA_ELEGIDA="$RANURA"
        trap 'ranura_soltar' EXIT
    else
        ranura_exigir "$RANURA" || exit 2
        RANURA_ELEGIDA="$RANURA"
    fi
    if [ -n "${BUNDLE_ID:-}" ] && [ "$BUNDLE_ID" != "$(ranura_bundle "$RANURA_ELEGIDA")" ]; then
        echo "error: RANURA=$RANURA_ELEGIDA exige el bundle «$(ranura_bundle "$RANURA_ELEGIDA")», no «${BUNDLE_ID}»." >&2
        exit 2
    fi
    BUNDLE_ID="$(ranura_bundle "$RANURA_ELEGIDA")" || exit 2
    if [ -z "${APP:-}" ]; then
        APP="$(ranura_app "$RANURA_ELEGIDA")" || exit 2
    fi
fi
BUNDLE_ID="${BUNDLE_ID:-$BRIDA_IDENTIFICADOR}"
if ! identificador_valido "$BUNDLE_ID"; then
    echo "error: BUNDLE_ID no es un identificador de app: $BUNDLE_ID" >&2
    exit 2
fi
# De aquí en adelante, el base de ESTE paquete: es el que se sella y del que cuelga todo lo demás.
BRIDA_IDENTIFICADOR="$(identificador_base "$BUNDLE_ID")"
ES_PRUEBAS=0
ES_CAPTURA=0
case "$BUNDLE_ID" in
    "$BRIDA_IDENTIFICADOR.pruebas"*) ES_PRUEBAS=1 ;;
    "$BRIDA_IDENTIFICADOR.capturas-"*) ES_CAPTURA=1 ;;
esac
FIRMA="${FIRMA:-}"
TEAM_ID=""
if [ "$ES_PRUEBAS" -eq 1 ]; then
    case "$FIRMA" in
        ""|estable) FIRMA=estable ;;
        *)
            echo "error: el bundle de pruebas debe firmarse con la identidad estable (FIRMA=estable);" >&2
            echo "       con firma ad hoc macOS pediría el acceso al volumen en cada compilación." >&2
            exit 2
            ;;
    esac
else
    FIRMA="${FIRMA:-adhoc}"
fi
case "$FIRMA" in
    estable|equipo|distribucion|proyecto|adhoc) ;;
    *) echo "error: FIRMA debe ser estable, equipo, distribucion, proyecto o adhoc" >&2; exit 2 ;;
esac
case "$FIRMA:${BRIDA_TERMINAL_INTERNO:-0}" in
    distribucion:1|proyecto:1)
        echo "error: BRIDA_TERMINAL_INTERNO abre cualquier programa desde la App: es solo para probar, no para distribuir" >&2
        exit 2 ;;
esac
# estable, equipo, distribucion y proyecto firman con certificado y requisito designado fijo; solo
# cambian la identidad y el llavero de donde sale.
FIRMA_CON_IDENTIDAD=0
case "$FIRMA" in estable|equipo|distribucion|proyecto) FIRMA_CON_IDENTIDAD=1 ;; esac
# Se comprueban antes de compilar: un repositorio mal escrito dejaría la app publicada
# sin actualizaciones, y nadie lo vería hasta la versión siguiente.
BRIDA_PUBLICACION_REPOSITORIO="${BRIDA_PUBLICACION_REPOSITORIO:-}"
BRIDA_PUBLICACION_CLAVE="${BRIDA_PUBLICACION_CLAVE:-}"
if [ -n "$BRIDA_PUBLICACION_REPOSITORIO" ] &&
        ! printf '%s' "$BRIDA_PUBLICACION_REPOSITORIO" | LC_ALL=C /usr/bin/grep -Eqx '[A-Za-z0-9._-]+/[A-Za-z0-9._-]+'; then
    echo "error: BRIDA_PUBLICACION_REPOSITORIO debe ser «propietario/repositorio»" >&2
    exit 2
fi
if [ -n "$BRIDA_PUBLICACION_REPOSITORIO$BRIDA_PUBLICACION_CLAVE" ]; then
    if [ -z "$BRIDA_PUBLICACION_REPOSITORIO" ] || [ -z "$BRIDA_PUBLICACION_CLAVE" ]; then
        echo "error: BRIDA_PUBLICACION_REPOSITORIO y BRIDA_PUBLICACION_CLAVE van juntas" >&2
        exit 2
    fi
    if ! printf '%s' "$BRIDA_PUBLICACION_CLAVE" | LC_ALL=C /usr/bin/grep -Eqx '[A-Za-z0-9+/]{43}='; then
        echo "error: BRIDA_PUBLICACION_CLAVE debe ser una clave pública Ed25519 en base64" >&2
        exit 2
    fi
fi
BRIDA_EQUIPO="${BRIDA_EQUIPO:-}"
# Cada ranura tiene su app; la ranura 1 conserva el nombre antiguo. Si el
# bundle lleva sufijo .N, la app es «Brida Pruebas N.app».
case "$BUNDLE_ID" in
    "$BRIDA_IDENTIFICADOR.pruebas")
        APP_PREDETERMINADO="$HOME/Applications/Brida Pruebas.app" ;;
    "$BRIDA_IDENTIFICADOR.pruebas".*)
        APP_PREDETERMINADO="$HOME/Applications/Brida Pruebas ${BUNDLE_ID##*.}.app" ;;
    *)
        APP_PREDETERMINADO="$BRIDA_BUILDS/Brida.app" ;;
esac
APP="${APP:-$APP_PREDETERMINADO}"
APP_FINAL="$APP"
# La ranura de escritura la fija la RUTA de la app, no el bundle ID: una app
# «Brida Pruebas N.app» solo se escribe con el candado de la ranura N, y RANURA
# no puede apuntar a otra.
RANURA_DESTINO="$(ranura_de_ruta "$APP_FINAL")"
if [ -n "$RANURA_DESTINO" ] && [ -n "$RANURA_ELEGIDA" ] && [ "$RANURA_DESTINO" != "$RANURA_ELEGIDA" ]; then
    echo "error: «${APP_FINAL}» es de la ranura $RANURA_DESTINO, pero RANURA=$RANURA_ELEGIDA." >&2
    exit 2
fi
case "$APP" in
    *".antes-"*|*".respaldo-"*|*".revertida-"*|*".fallida-"*)
        echo "error: APP no puede ser una copia de respaldo: $APP" >&2
        exit 2
        ;;
esac
# Requisito designado de la app que se va a sustituir: es la identidad que TCC
# ya tiene concedida (volumen extraíble incluido). Si cambia, macOS vuelve a
# pedir el permiso; se comprueba antes de tocar nada, no después de firmar.
REQUISITO_PREVIO=""
if [ -d "$APP_FINAL" ]; then
    REQUISITO_PREVIO="$(identidad_requisito "$APP_FINAL")"
fi
# Validación de política sin compilar ni firmar: la usan las pruebas del
# instalador para comprobar el aislamiento de Brida Pruebas.
if [ "${EMPAQUETAR_VALIDAR:-0}" = "1" ]; then
    echo "validación de empaquetado: bundle=$BUNDLE_ID firma=$FIRMA app=$APP ranura=${RANURA_ELEGIDA:-—}"
    exit 0
fi
WIDGET_ID="$BUNDLE_ID.BridaWidget"
SHARE_ID="$BUNDLE_ID.BridaCompartir"
BARRA_ID="$BUNDLE_ID.barra"
# Entitlements mínimos: el hardened runtime cierra el micrófono, que la app usa.
ENTITLEMENTS="$ROOT/Brida.entitlements"
WIDGET_ENTITLEMENTS="$ROOT/Sources/BridaWidget/BridaWidget.entitlements"
SHARE_ENTITLEMENTS="$ROOT/Sources/BridaCompartir/BridaCompartir.entitlements"
# La barra recibe el sonido de las apps a las que se les cambia el volumen; con runtime reforzado, macOS lo exige declarado.
BARRA_ENTITLEMENTS="$ROOT/BarraBrida/BridaBarra.entitlements"
# Ensayo de la firma sobre un bundle ya montado: no compila, no consulta el
# llavero, no firma la sonda que mide la identidad y no modifica el bundle.
if [ -n "${EMPAQUETAR_ENSAYO:-}" ]; then
    if [ ! -d "$EMPAQUETAR_ENSAYO/Contents" ]; then
        echo "error: EMPAQUETAR_ENSAYO debe ser un .app ya montado: $EMPAQUETAR_ENSAYO" >&2
        exit 2
    fi
    IDENTIDAD="IDENTIDAD-DE-ENSAYO"
    IDENTIDAD_VISIBLE="$IDENTIDAD ($FIRMA)"
    LLAVERO="LLAVERO-DE-ENSAYO"
    HOJA_IDENTIDAD="0000000000000000000000000000000000000000"
    case "$FIRMA" in
        equipo|distribucion)
            TEAM_ID="${BRIDA_EQUIPO:-EQUIPO0000}"
            if ! identidad_equipo_valido "$TEAM_ID"; then
                echo "error: BRIDA_EQUIPO no es un Team ID válido" >&2
                exit 1
            fi ;;
        estable|proyecto) TEAM_ID="not set" ;;
    esac
    mkdir -p "$BRIDA_TMP"
    EMPAQUETAR_TMP="$(/usr/bin/mktemp -d "$BRIDA_TMP/ensayo-firma.XXXXXX")"
    trap '/bin/rm -rf "$EMPAQUETAR_TMP"; [ "${RANURA_TOMADA:-0}" != 1 ] || ranura_soltar' EXIT
    FIRMA_ENSAYO=1
    firma_bundle "$EMPAQUETAR_ENSAYO"
    exit 0
fi
FIRMA_ENSAYO=0
mkdir -p "$BRIDA_BUILDS" "$BRIDA_TMP" || {
    echo "error: no se pudieron preparar BRIDA_BUILDS/BRIDA_TMP" >&2
    exit 1
}
EMPAQUETAR_TMP="$(/usr/bin/mktemp -d "$BRIDA_TMP/empaquetar.XXXXXX")" || {
    echo "error: no se pudo crear el borrador temporal en BRIDA_TMP=$BRIDA_TMP" >&2
    exit 1
}
# Quita un árbol aunque tenga subcarpetas de solo lectura (rm no puede vaciarlas
# sin permiso de escritura). Devuelve 1 si al final queda algo.
quitar_arbol() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    find "$1" -type d -exec chmod u+rwx {} + 2>/dev/null || true
    /bin/rm -rf "$1" 2>/dev/null || true
    [ ! -e "$1" ] && [ ! -L "$1" ]
}
limpiar_borradores() {
    codigo=$?
    trap - EXIT HUP INT TERM
    respaldo_ok=1
    if [ "$codigo" -ne 0 ] && [ -n "${APP_REEMPLAZO_BACKUP:-}" ] \
            && { [ -e "$APP_REEMPLAZO_BACKUP" ] || [ -L "$APP_REEMPLAZO_BACKUP" ]; } \
            && [ ! -e "$APP_FINAL" ] && [ ! -L "$APP_FINAL" ]; then
        if ! mv "$APP_REEMPLAZO_BACKUP" "$APP_FINAL"; then
            echo "error: no se pudo restaurar la app anterior desde $APP_REEMPLAZO_BACKUP" >&2
            codigo=1
            respaldo_ok=0
        fi
    fi
    if [ -n "${APP_PROMOCION_DIR:-}" ]; then
        dar_de_baja_staging "$APP_PROMOCION_DIR" "${APP_STAGING:-}"
    fi
    if [ -n "${APP_PROMOCION_DIR:-}" ] && ! quitar_arbol "$APP_PROMOCION_DIR"; then
        echo "aviso: no se pudo borrar la carpeta de montaje $APP_PROMOCION_DIR" >&2
        codigo=1
    fi
    # Con la restauración fallida, el respaldo es la única copia de la app anterior: se conserva.
    if [ "$respaldo_ok" -eq 1 ] && [ -n "${RESPALDO_DIR:-}" ] && ! quitar_arbol "$RESPALDO_DIR"; then
        echo "aviso: no se pudo borrar el respaldo temporal $RESPALDO_DIR" >&2
        codigo=1
    fi
    if [ -n "${EMPAQUETAR_TMP:-}" ] && ! quitar_arbol "$EMPAQUETAR_TMP"; then
        echo "aviso: no se pudo borrar el borrador temporal $EMPAQUETAR_TMP" >&2
        codigo=1
    fi
    # Libera la ranura tomada por este proceso (no la de un antecesor).
    if [ "${RANURA_TOMADA:-0}" = 1 ]; then
        ranura_soltar
    fi
    exit "$codigo"
}
APP_PROMOCION_DIR=""
APP_STAGING=""
APP_REEMPLAZO_BACKUP=""
RESPALDO_DIR=""
trap limpiar_borradores EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# En una ranura de pruebas solo se escribe con su candado propio y con su app
# parada. RANURA=auto ya tomó el candado arriba; RANURA=N exige haberlo tomado antes
# (ranura_asignar en el shell que lanza este script).
if [ -n "$RANURA_DESTINO" ]; then
    ranura_guardia_empaquetado "$RANURA_DESTINO" "$APP_FINAL" || exit 3
fi
TMPDIR="$EMPAQUETAR_TMP"
export TMPDIR
# El scratch de SwiftPM es de este árbol: vive en BRIDA_BUILDS, derivado de la
# ruta del paquete, y se conserva entre compilaciones. Un llamador puede aportar
# otro (SCRATCH), pero nunca uno que ya use otro árbol: su binario se empaquetaría
# como si fuera de este.
if [ -z "${SCRATCH:-}" ]; then
    SCRATCH="$BRIDA_BUILDS/scratch/$(printf '%s' "$ROOT" | /usr/bin/shasum -a 256 | cut -c1-16)"
fi
mkdir -p "$SCRATCH"
MARCA_ARBOL="$SCRATCH/.brida-arbol"
if [ -f "$MARCA_ARBOL" ] && [ "$(cat "$MARCA_ARBOL")" != "$ROOT" ]; then
    echo "error: el scratch $SCRATCH es de otro árbol ($(cat "$MARCA_ARBOL")); usa otro SCRATCH" >&2
    exit 2
fi
printf '%s\n' "$ROOT" > "$MARCA_ARBOL"
LS_MIN="27.0"
# Identidad local estable para que TCC no vuelva a pedir el volumen en cada
# compilación. Sin Apple Developer, sin sudo y sin tocar la confianza.
LLAVERO="$HOME/Library/Keychains/brida-firma.keychain-db"
LLAVERO_INICIO="$HOME/Library/Keychains/login.keychain-db"
IDENTIDAD="Brida local"
IDENTIDAD_VISIBLE="$IDENTIDAD"
# La versión de Brida se escribe solo en ese archivo: de él la toman la app, el backend y el MCP.
VERSION="$(cat "$BACKEND_ORIGEN/gestor_modelos/RELEASE_VERSION")"
# La fecha del commit, y no la de hoy: el mismo código empaquetado otro día da el mismo manifiesto.
if [ -z "${BUILD_NUMBER:-}" ]; then
    BUILD_NUMBER="$(TZ=UTC0 git -C "$ROOT" log -1 --date=format-local:%Y.%m.%d --format=%cd 2>/dev/null || true)"
    BUILD_NUMBER="${BUILD_NUMBER:-$(date -u '+%Y.%m.%d')}"
fi
case "$BUILD_NUMBER" in
    ''|.*|*.|*..*|*[!0-9.]*|*.*.*.*)
        echo "error: BUILD_NUMBER debe tener de uno a tres números separados por puntos" >&2
        exit 2
        ;;
esac
# Configuración: `CONFIG=release ./empaquetar.sh` para el bundle de aceptación.
CONFIG="${CONFIG:-debug}"
# Variante de color del icono: `ICONO=<tema> ./empaquetar.sh` (brida, grafito, ambar,
# coral, violeta o bosque). Sin ICONO, el icono del bundle es el de Brida.
ICONO="${ICONO:-}"
# La marca vive junto a App/ (en el árbol compartido y en cada copia privada,
# donde `marca` es un enlace al árbol compartido): el empaquetado se resuelve
# desde la copia que se compila, nunca desde una ruta absoluta del árbol.
MARCA_RAIZ="$ROOT/../marca"
if [ ! -d "$MARCA_RAIZ" ]; then
    MARCA_RAIZ="${BRIDA_APP_ROOT%/}/../marca"
    if [ -d "$MARCA_RAIZ" ]; then
        echo "==> Marca tomada del checkout base: $MARCA_RAIZ"
    fi
fi
if [ ! -d "$MARCA_RAIZ" ]; then
    echo "error: no se encontró marca en $ROOT/../marca ni en ${BRIDA_APP_ROOT%/}/../marca" >&2
    exit 1
fi
MARCA="$MARCA_RAIZ/icono-final"
if [ -n "$ICONO" ] && [ ! -f "$MARCA/variantes/$ICONO/Brida-$ICONO.icns" ]; then
    echo "error: ICONO=$ICONO no existe en $MARCA/variantes (brida, grafito, ambar, coral, violeta, bosque)" >&2
    exit 1
fi

seguridad_acotada() {
    /usr/bin/timeout -k 20 3 /usr/bin/security "$@"
}

if [ "$FIRMA" = "estable" ]; then
    if [ -L "$LLAVERO" ] || [ "$LLAVERO" = "$LLAVERO_INICIO" ]; then
        echo "error: el llavero de firma debe ser un archivo separado de Inicio de sesión" >&2
        exit 1
    fi
    lista_llaveros="$(seguridad_acotada list-keychains -d user 2>/dev/null || true)"
    if [ -z "$lista_llaveros" ] || printf '%s\n' "$lista_llaveros" | /usr/bin/grep -Fq "$LLAVERO"; then
        echo "error: la lista de búsqueda debe estar disponible y excluir el llavero de firma" >&2
        exit 1
    fi
    if [ ! -f "$LLAVERO" ]; then
        echo "error: falta el llavero de firma local" >&2
        exit 1
    fi
    clave_llavero="$(seguridad_acotada find-generic-password -s "Brida firma local" -a Brida -w "$LLAVERO_INICIO" 2>/dev/null || true)"
    if [ -z "$clave_llavero" ] && [ -n "${BRIDA_FIRMA_SECRETOS:-}" ] && [ -f "$BRIDA_FIRMA_SECRETOS" ] && [ ! -L "$BRIDA_FIRMA_SECRETOS" ]; then
        fichero_secretos="$BRIDA_FIRMA_SECRETOS"
        modo_secretos="$(/usr/bin/stat -f '%Lp' "$fichero_secretos" 2>/dev/null || true)"
        propietario_secretos="$(/usr/bin/stat -f '%u' "$fichero_secretos" 2>/dev/null || true)"
        if [ "$modo_secretos" = "600" ] && [ "$propietario_secretos" = "$(/usr/bin/id -u)" ]; then
            clave_llavero="$(/usr/bin/awk -F= '$1 == "BRIDA_FIRMA_KEYCHAIN_PASSWORD" { sub(/^[^=]*=/, ""); gsub(/^["\047]|["\047]$/, ""); print; exit }' "$fichero_secretos")"
        fi
    fi
    if [ -z "$clave_llavero" ]; then
        echo "error: no hay contraseña no interactiva para el llavero de firma" >&2
        exit 1
    fi
    if ! printf 'unlock-keychain -p "%s" "%s"\n' "$clave_llavero" "$LLAVERO" |
            seguridad_acotada -i >/dev/null 2>&1; then
        unset clave_llavero
        echo "error: no se pudo desbloquear el llavero de firma antes de compilar" >&2
        exit 1
    fi
    if ! seguridad_acotada set-keychain-settings "$LLAVERO" >/dev/null 2>&1; then
        unset clave_llavero
        echo "error: no se pudo configurar el llavero de firma sin caducidad" >&2
        exit 1
    fi
    if ! printf 'set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "%s" "%s"\n' \
            "$clave_llavero" "$LLAVERO" | seguridad_acotada -i >/dev/null 2>&1; then
        unset clave_llavero
        echo "error: no se pudo limitar la clave a herramientas de firma conocidas" >&2
        exit 1
    fi
    unset clave_llavero
    if ! seguridad_acotada find-identity -p codesigning "$LLAVERO" 2>/dev/null |
            /usr/bin/grep -Fq "\"$IDENTIDAD\""; then
        echo "error: no se encontró la identidad estable '$IDENTIDAD' en el llavero de firma" >&2
        exit 1
    fi
    HOJA_IDENTIDAD="$(identidad_hoja "$IDENTIDAD" "$LLAVERO")"
    if [ -z "$HOJA_IDENTIDAD" ]; then
        echo "error: no se pudo medir el certificado con el que firma '$IDENTIDAD'." >&2
        exit 1
    fi
    REQUISITO_ESPERADO="$(identidad_esperada "$BUNDLE_ID" "$HOJA_IDENTIDAD")"
    if ! TEAM_ID="$(identidad_team_id "$IDENTIDAD" "$LLAVERO")"; then
        echo "error: no se pudo leer el TeamIdentifier de '$IDENTIDAD' (la causa de codesign está arriba)." >&2
        exit 1
    fi
elif [ "$FIRMA" = "equipo" ] || [ "$FIRMA" = "distribucion" ]; then
    # Sin equipo pedido se conserva el de la Brida instalada: con otro, macOS y el llavero la tratarían como otra app.
    for instalada in "$HOME/Applications/Brida.app" /Applications/Brida.app; do
        [ -z "$BRIDA_EQUIPO" ] && [ -d "$instalada" ] || continue
        BRIDA_EQUIPO="$(/usr/bin/codesign -dv "$instalada" 2>&1 | /usr/bin/sed -n 's/^TeamIdentifier=//p')"
        identidad_equipo_valido "$BRIDA_EQUIPO" || BRIDA_EQUIPO=""
    done
    if [ -n "$BRIDA_EQUIPO" ] && ! identidad_equipo_valido "$BRIDA_EQUIPO"; then
        echo "error: BRIDA_EQUIPO no es un Team ID válido" >&2
        exit 1
    fi
    # La clave privada la creó Xcode en Inicio de sesión con acceso para
    # codesign: no hay llavero que desbloquear ni contraseña que leer. Se elige
    # la identidad por su SHA-1 tras comprobar su equipo firmando una sonda.
    LLAVERO="$LLAVERO_INICIO"
    IDENTIDAD=""
    CLASE_IDENTIDAD="Apple Development"
    [ "$FIRMA" = equipo ] || CLASE_IDENTIDAD="Developer ID Application"
    for candidata in $(seguridad_acotada find-identity -v -p codesigning "$LLAVERO" 2>/dev/null |
            /usr/bin/sed -n 's/^ *[0-9][0-9]*) \([0-9A-F]\{40\}\) "'"$CLASE_IDENTIDAD"': .*"$/\1/p'); do
        equipo_candidata="$(identidad_team_id "$candidata" "$LLAVERO" 2>/dev/null || true)"
        if identidad_equipo_valido "$equipo_candidata" &&
                [ "$equipo_candidata" = "${BRIDA_EQUIPO:-$equipo_candidata}" ]; then
            IDENTIDAD="$candidata"
            BRIDA_EQUIPO="$equipo_candidata"
            break
        fi
    done
    if [ -z "$IDENTIDAD" ]; then
        echo "error: no hay una identidad $CLASE_IDENTIDAD válida${BRIDA_EQUIPO:+ del equipo $BRIDA_EQUIPO}" >&2
        echo "       en Inicio de sesión. Créala en Xcode › Ajustes › Apple Accounts ›" >&2
        echo "       Manage Certificates y comprueba el intermedio Apple WWDR G3." >&2
        exit 1
    fi
    IDENTIDAD_VISIBLE="$CLASE_IDENTIDAD · equipo $BRIDA_EQUIPO · $IDENTIDAD"
    # El requisito por defecto de un certificado de Apple ancla en el nombre
    # común, no en la hoja; la huella SHA-1 del certificado es el propio
    # identificador de la identidad, y es lo que `certificate leaf = H"…"` compara.
    HOJA_IDENTIDAD="$(printf '%s' "$IDENTIDAD" | /usr/bin/tr 'A-F' 'a-f')"
    REQUISITO_ESPERADO="$(identidad_esperada "$BUNDLE_ID" "$HOJA_IDENTIDAD")"
    # Una app publicada ancla en el equipo y no en el certificado: el Developer ID se
    # renueva y la versión siguiente tiene que seguir siendo la misma app para macOS.
    [ "$FIRMA" = equipo ] ||
        REQUISITO_ESPERADO="$(identidad_esperada_distribucion "$BUNDLE_ID" "$BRIDA_EQUIPO")"
    TEAM_ID="$BRIDA_EQUIPO"
elif [ "$FIRMA" = "proyecto" ]; then
    . "$ROOT/scripts/certificado-proyecto.sh"
    certificado_abrir "${BRIDA_CERTIFICADO_PROYECTO:?indica la carpeta del certificado del proyecto}" || exit 1
    IDENTIDAD_VISIBLE="certificado del proyecto · $IDENTIDAD"
    HOJA_IDENTIDAD="$(printf '%s' "$IDENTIDAD" | /usr/bin/tr 'A-F' 'a-f')"
    REQUISITO_ESPERADO="$(identidad_esperada "$BUNDLE_ID" "$HOJA_IDENTIDAD")"
    TEAM_ID="not set"
fi

case "$FIRMA" in
    equipo|distribucion) IDENTIDAD_TIPO=equipo; IDENTIDAD_VALOR="$TEAM_ID" ;;
    estable) IDENTIDAD_TIPO=certificado; IDENTIDAD_VALOR="$HOJA_IDENTIDAD" ;;
    proyecto) IDENTIDAD_TIPO=proyecto; IDENTIDAD_VALOR="$HOJA_IDENTIDAD" ;;
    adhoc) IDENTIDAD_TIPO=adhoc; IDENTIDAD_VALOR="" ;;
esac

# La identidad que TCC ya concedió (el volumen extraíble entre otros permisos)
# es el requisito designado de la app que se sustituye. Cambiarlo cuesta una
# concesión nueva por app, así que rotarlo es una decisión explícita y nunca un
# efecto colateral de recompilar o de cambiar de tipo de firma. El artefacto de
# `build/` no es una app instalada: TCC nunca lo tuvo en cuenta, porque lo que
# se instala es una copia.
ARTEFACTO=0
case "$APP" in
    "$BRIDA_BUILDS"/*) ARTEFACTO=1 ;;
esac
if [ "$ARTEFACTO" -eq 0 ] && [ -n "$REQUISITO_PREVIO" ] && identidad_estable "$REQUISITO_PREVIO"; then
    if [ "$FIRMA_CON_IDENTIDAD" -ne 1 ]; then
        echo "AVISO: $APP está firmada con una identidad estable y esta compilación" >&2
        echo "       sería ad hoc; perdería la identidad que TCC reconoce y macOS" >&2
        echo "       volvería a pedir el acceso al volumen. instalar.sh rechazará" >&2
        echo "       instalarla sobre una Brida con permisos." >&2
    elif [ "$REQUISITO_PREVIO" != "$REQUISITO_ESPERADO" ]; then
        if [ "${PERMITIR_ROTACION_IDENTIDAD:-0}" = "1" ]; then
            echo "AVISO: la identidad de firma cambia respecto a la compilación anterior;" >&2
            echo "       macOS volverá a pedir el acceso al volumen extraíble una vez." >&2
            echo "       antes:  $REQUISITO_PREVIO" >&2
            echo "       ahora:  $REQUISITO_ESPERADO" >&2
        else
            echo "error: la identidad de firma de $APP cambia en esta compilación." >&2
            echo "       antes:  $REQUISITO_PREVIO" >&2
            echo "       ahora:  $REQUISITO_ESPERADO" >&2
            echo "       TCC ancla el permiso del volumen extraíble a ese requisito: al" >&2
            echo "       cambiarlo, macOS volverá a pedirlo una vez por app. Conserva el" >&2
            echo "       llavero '$(basename "$LLAVERO")' y su certificado, o repite con" >&2
            echo "       PERMITIR_ROTACION_IDENTIDAD=1 si la rotación es deliberada." >&2
            exit 1
        fi
    fi
fi

# La puerta se construye con el toolchain propio y un target exclusivo de builds/. No se
# reutiliza el binario de otra build ni se deja una App a medio empaquetar si falla.
BRIDA_RUST_RUNTIME="${BRIDA_RUST_RUNTIME:-$HOME/AI/runtimes/rust}"
case "$BRIDA_RUST_RUNTIME" in
    /*) ;;
    *) echo "error: BRIDA_RUST_RUNTIME debe ser una ruta absoluta al toolchain de ~/AI/runtimes/rust" >&2; exit 2 ;;
esac
if [ -d "$BRIDA_RUST_RUNTIME" ]; then
    RUSTUP_HOME="$BRIDA_RUST_RUNTIME/rustup"
    CARGO_HOME="$BRIDA_RUST_RUNTIME/cargo"
else
    # En un clon recién hecho no existe esa carpeta: sirve el Rust que instala rustup.
    RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
    CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"
    BRIDA_RUST_RUNTIME="$CARGO_HOME"
fi
RUSTUP="$CARGO_HOME/bin/rustup"
CARGO="$CARGO_HOME/bin/cargo"
# Un gestor de paquetes deja rustup y cargo en su propia carpeta, no en la de cargo.
if [ ! -x "$RUSTUP" ] || [ ! -x "$CARGO" ]; then
    RUSTUP="$(command -v rustup || true)"
    CARGO="$(command -v cargo || true)"
fi
if [ ! -x "$RUSTUP" ] || [ ! -x "$CARGO" ]; then
    echo "error: falta Rust. Instálalo desde https://rustup.rs o indica su carpeta en BRIDA_RUST_RUNTIME" >&2
    exit 1
fi
export RUSTUP_HOME CARGO_HOME
export PATH="$CARGO_HOME/bin:$PATH"
if ! "$RUSTUP" target list --installed 2>/dev/null | grep -Fqx 'aarch64-apple-darwin'; then
    echo "error: el toolchain $BRIDA_RUST_RUNTIME no tiene instalado el target aarch64-apple-darwin" >&2
    echo "       instala ese target en el toolchain de Brida y vuelve a empaquetar" >&2
    exit 1
fi
RUST_SOURCE="$BACKEND_ORIGEN/rust"
if [ ! -f "$RUST_SOURCE/Cargo.toml" ] || [ ! -f "$RUST_SOURCE/Cargo.lock" ]; then
    echo "error: falta el workspace Rust de Brida con Cargo.lock en $RUST_SOURCE" >&2
    exit 1
fi
# Las licencias se leen de los crates ya descargados; en un clon recién hecho aún no están.
"$CARGO" fetch --locked --quiet --manifest-path "$RUST_SOURCE/Cargo.toml" || {
    echo "error: no se pudieron descargar los crates de $RUST_SOURCE/Cargo.lock" >&2
    exit 1
}
echo "==> Comprobando las licencias de lo que viaja en la app"
CARGO="$CARGO" /usr/bin/python3 -I -B "$ROOT/scripts/licencias.py" comprobar || exit 1
RUST_ROOT_HASH="$(printf '%s' "$ROOT" | /usr/bin/shasum -a 256 | /usr/bin/cut -c1-16)"
RUST_TARGET_DIR="$BRIDA_BUILDS/scratch/$RUST_ROOT_HASH/rust-target"
if ! mkdir -p "$RUST_TARGET_DIR"; then
    echo "error: no se pudo preparar el CARGO_TARGET_DIR propio en $RUST_TARGET_DIR" >&2
    exit 1
fi
echo "==> Compilando brida (release, aarch64-apple-darwin) con $BRIDA_RUST_RUNTIME"
# rustc deja en el binario las rutas de las fuentes para los mensajes de pánico: se cambian por prefijos neutros.
if ! (cd "$RUST_SOURCE" && CARGO_TARGET_DIR="$RUST_TARGET_DIR" \
        RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$(pwd -P)=/brida --remap-path-prefix=$(cd "$CARGO_HOME" && pwd -P)=/cargo --remap-path-prefix=$(cd "$RUSTUP_HOME" && pwd -P)=/rustup" \
        "$CARGO" build --locked --release --jobs 4 --target aarch64-apple-darwin --package brida-puerta); then
    echo "error: falló la compilación release arm64 de backend/rust/app; no se generará la App" >&2
    exit 1
fi
BRIDA_RUST_BINARIO="$RUST_TARGET_DIR/aarch64-apple-darwin/release/brida"
if [ ! -f "$BRIDA_RUST_BINARIO" ] || [ ! -x "$BRIDA_RUST_BINARIO" ]; then
    echo "error: Cargo no dejó un ejecutable brida arm64 en $BRIDA_RUST_BINARIO" >&2
    exit 1
fi

# El terminal se compila aparte, una vez por huella, con su propio Rust. Quien no lo tenga empaqueta sin él y la app lo dice; lo
# que se distribuye lo lleva siempre.
TERMINAL_PIEZAS=""
if [ "$FIRMA" = distribucion ] || [ "$FIRMA" = proyecto ] || "$BACKEND_ORIGEN/terminal/compilar.sh" se-puede; then
    if ! TERMINAL_PIEZAS="$("$BACKEND_ORIGEN/terminal/compilar.sh")"; then
        echo "error: no se pudo compilar el terminal; no se generará la App" >&2
        exit 1
    fi
else
    echo "AVISO: esta App no llevará el terminal: falta su Rust. Lo prepara backend/terminal/compilar.sh" >&2
fi

# El usuario final recibe el helper ya compilado. La identidad incluye la
# versión declarada y el hash de fuente para que solo una fuente nueva cree
# otra clave de operador en el llavero.
OPERADOR_VERSION_DECLARADA="1"
OPERADOR_FUENTE="$BACKEND_ORIGEN/gestor_modelos/operador/gestor-operador.swift"
if [ ! -f "$OPERADOR_FUENTE" ]; then
    echo "error: falta la fuente del firmador de operador en $OPERADOR_FUENTE" >&2
    exit 1
fi
OPERADOR_HUELLA_FUENTE="$(/usr/bin/shasum -a 256 "$OPERADOR_FUENTE" | /usr/bin/awk '{print $1}')"
case "$OPERADOR_HUELLA_FUENTE" in
    *[!0-9a-f]*|'') echo "error: no se pudo calcular la huella fuente del firmador de operador" >&2; exit 1 ;;
esac
if [ "${#OPERADOR_HUELLA_FUENTE}" -ne 64 ]; then
    echo "error: la huella fuente del firmador de operador no tiene 64 caracteres" >&2
    exit 1
fi
OPERADOR_BUILD="$SCRATCH/gestor-operador"
mkdir -p "$OPERADOR_BUILD/module-cache"
cp "$OPERADOR_FUENTE" "$OPERADOR_BUILD/main.swift"
printf 'let versionDeclaradaGestorOperador = "%s"\nlet huellaFuenteGestorOperador = "%s"\n' \
    "$OPERADOR_VERSION_DECLARADA" "$OPERADOR_HUELLA_FUENTE" > "$OPERADOR_BUILD/BuildInfo.swift"
if ! brida_swiftc -O -target "arm64-apple-macosx$LS_MIN" \
    -module-cache-path "$OPERADOR_BUILD/module-cache" \
    "$OPERADOR_BUILD/main.swift" "$OPERADOR_BUILD/BuildInfo.swift" \
    -o "$OPERADOR_BUILD/gestor-operador"; then
    echo "error: falló la compilación arm64 del firmador de operador" >&2
    exit 1
fi
if [ ! -x "$OPERADOR_BUILD/gestor-operador" ] || \
        ! brida_lipo -verify_arch arm64 "$OPERADOR_BUILD/gestor-operador"; then
    echo "error: el firmador de operador no es un ejecutable arm64" >&2
    exit 1
fi
printf '{"arquitectura":"arm64","huella_fuente":"%s","version_declarada":"%s"}\n' \
    "$OPERADOR_HUELLA_FUENTE" "$OPERADOR_VERSION_DECLARADA" \
    > "$OPERADOR_BUILD/gestor-operador.manifest.json"

# El navegador sin ventana con el que `busqueda_web.py` abre la página de resultados del buscador.
NAVEGADOR_BUILD="$SCRATCH/brida-navegador"
mkdir -p "$NAVEGADOR_BUILD/module-cache"
cp "$BACKEND_ORIGEN/gestor_modelos/navegador/brida-navegador.swift" "$NAVEGADOR_BUILD/main.swift"
if ! brida_swiftc -swift-version 6 -O -target "arm64-apple-macosx$LS_MIN" \
        -module-cache-path "$NAVEGADOR_BUILD/module-cache" \
        "$NAVEGADOR_BUILD/main.swift" -o "$NAVEGADOR_BUILD/brida-navegador" || \
        ! brida_lipo -verify_arch arm64 "$NAVEGADOR_BUILD/brida-navegador"; then
    echo "error: falló la compilación arm64 del navegador de búsquedas" >&2
    exit 1
fi

# swift recibe --package-path: el paquete se localiza desde ROOT y el empaquetado no depende del directorio desde el que se lance.
if [ "$ES_PRUEBAS" -eq 1 ]; then
    echo "==> Construyendo Brida Pruebas ($CONFIG, swift build -j 4, Atajos del sistema desactivados)"
    BRIDA_PRUEBAS=1 brida_swift_build -c "$CONFIG" -j 4 --package-path "$ROOT" --scratch-path "$SCRATCH"
    BIN="$(BRIDA_PRUEBAS=1 brida_swift_build -c "$CONFIG" --package-path "$ROOT" --scratch-path "$SCRATCH" --show-bin-path)/GestorModelos"
else
    echo "==> Construyendo Brida ($CONFIG, swift build -j 4, scratch del árbol en BRIDA_BUILDS)"
    if [ "$ES_CAPTURA" -eq 1 ]; then
        # La familia de capturas conserva los escenarios y fixtures de demostración:
        # solo la app de producto activa la exclusión.
        brida_swift_build -c "$CONFIG" -j 4 --package-path "$ROOT" --scratch-path "$SCRATCH"
        BIN="$(brida_swift_build -c "$CONFIG" --package-path "$ROOT" --scratch-path "$SCRATCH" --show-bin-path)/GestorModelos"
    else
        BRIDA_SIN_CAPTURAS=1 brida_swift_build -c "$CONFIG" -j 4 --package-path "$ROOT" --scratch-path "$SCRATCH"
        BIN="$(BRIDA_SIN_CAPTURAS=1 brida_swift_build -c "$CONFIG" --package-path "$ROOT" --scratch-path "$SCRATCH" --show-bin-path)/GestorModelos"
    fi
fi

if [ ! -x "$BIN" ]; then
    echo "error: ejecutable no encontrado en $BIN" >&2
    exit 1
fi

# WidgetKit necesita un producto Xcode de tipo app-extension: un executableTarget
# SwiftPM enlaza con main normal y ExtensionFoundation no puede arrancarlo.
case "$CONFIG" in
    debug) WIDGET_CONFIG="Debug" ;;
    release) WIDGET_CONFIG="Release" ;;
    *) echo "error: CONFIG debe ser debug o release" >&2; exit 1 ;;
esac
# Una copia que no es la instalación canónica no registra su barra. Si quedó un trabajo de
# launchd de una copia anterior con esa etiqueta, se da de baja antes de empaquetar.
if [ "$BUNDLE_ID" != "$BRIDA_IDENTIFICADOR" ]; then
    launchctl bootout "gui/$(id -u)/$BARRA_ID" >/dev/null 2>&1 || true
fi
WIDGET_SCRATCH="${SCRATCH%/}/BridaWidget"
echo "==> Construyendo extensión WidgetKit Xcode ($WIDGET_CONFIG)"
xcodebuild -quiet -project "$ROOT/BridaWidget.xcodeproj" -scheme BridaWidget \
    -configuration "$WIDGET_CONFIG" -sdk macosx \
    -derivedDataPath "$WIDGET_SCRATCH" CODE_SIGNING_ALLOWED=NO \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    PRODUCT_BUNDLE_IDENTIFIER="$WIDGET_ID" build
WIDGET_PRODUCT="$WIDGET_SCRATCH/Build/Products/$WIDGET_CONFIG/BridaWidget.appex"
if [ ! -d "$WIDGET_PRODUCT" ]; then
    echo "error: extensión WidgetKit no encontrada en $WIDGET_PRODUCT" >&2
    exit 1
fi
SHARE_SCRATCH="${SCRATCH%/}/BridaCompartir"
echo "==> Construyendo extensión de compartir Xcode ($WIDGET_CONFIG)"
xcodebuild -quiet -project "$ROOT/BridaWidget.xcodeproj" -scheme BridaCompartir \
    -configuration "$WIDGET_CONFIG" -sdk macosx \
    -derivedDataPath "$SHARE_SCRATCH" CODE_SIGNING_ALLOWED=NO \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    PRODUCT_BUNDLE_IDENTIFIER="$SHARE_ID" build
SHARE_PRODUCT="$SHARE_SCRATCH/Build/Products/$WIDGET_CONFIG/BridaCompartir.appex"
if [ ! -d "$SHARE_PRODUCT" ]; then
    echo "error: extensión de compartir no encontrada en $SHARE_PRODUCT" >&2
    exit 1
fi

# Metadatos de App Intents (Atajos y Spotlight). SwiftPM emite los
# .swiftconstvalues y la extracción funciona; la descubribilidad en Atajos sigue
# pendiente de Developer ID. Sin metadatos, Spotlight no puede indexar la
# entidad de modelo.
METADATOS_INTENTS=""
if ! metadatos_intents_incluir "$TEAM_ID"; then
    echo "AVISO: sin TeamIdentifier real (firma $FIRMA); no se incrustan Metadata.appintents" >&2
elif command -v xcrun >/dev/null 2>&1 && xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
    INTERMEDIAS_INTENTS="$SCRATCH/out/Intermediates.noindex/GestorModelos.build/$WIDGET_CONFIG/GestorModelos-p.build/Objects-normal/arm64"
    if [ -d "$INTERMEDIAS_INTENTS" ]; then
        LISTA_FUENTES="$(/usr/bin/mktemp "$EMPAQUETAR_TMP/intents-fuentes.XXXXXX")"
        LISTA_CONSTVALORES="$(/usr/bin/mktemp "$EMPAQUETAR_TMP/intents-constvalores.XXXXXX")"
        find "$ROOT/Sources/GestorModelos" -name '*.swift' -print > "$LISTA_FUENTES"
        find "$INTERMEDIAS_INTENTS" -name '*.swiftconstvalues' -print > "$LISTA_CONSTVALORES"
        SALIDA_INTENTS="$EMPAQUETAR_TMP/intents"
        mkdir -p "$SALIDA_INTENTS"
        # La herramienta crea `Metadata.appintents` dentro de la carpeta que recibe.
        METADATOS_INTENTS="$SALIDA_INTENTS/Metadata.appintents"
        if xcrun appintentsmetadataprocessor \
            --output "$SALIDA_INTENTS" \
            --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
            --module-name GestorModelos \
            --sdk-root "$(xcrun --show-sdk-path)" \
            --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
            --platform-family macOS --deployment-target "$LS_MIN" \
            --target-triple "$(uname -m)-apple-macosx$LS_MIN" \
            --source-file-list "$LISTA_FUENTES" \
            --swift-const-vals-list "$LISTA_CONSTVALORES" \
            --app-shortcuts-app-name-override >"$SALIDA_INTENTS/registro.txt" 2>&1 \
            && [ -f "$METADATOS_INTENTS/extract.actionsdata" ]; then
            echo "==> Metadatos de App Intents extraídos"
        else
            # Sin ellos, Atajos y Siri no ven ninguna acción de Brida.
            grep "error:" "$SALIDA_INTENTS/registro.txt" | head -5 >&2
            echo "error: no se pudieron extraer los metadatos de App Intents" >&2
            exit 1
        fi
        rm -f "$LISTA_FUENTES" "$LISTA_CONSTVALORES"
    fi
fi

APP_PADRE="$(dirname -- "$APP_FINAL")"
mkdir -p "$APP_PADRE"
APP_PROMOCION_DIR="$(/usr/bin/mktemp -d "$APP_PADRE/.brida-promocion.XXXXXX")" || {
    echo "error: no se pudo crear el staging en el mismo volumen que $APP_FINAL" >&2
    exit 1
}
APP="$APP_PROMOCION_DIR/$(basename -- "$APP_FINAL")"
APP_STAGING="$APP"
echo "==> Ensamblando en staging: $APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ -n "$METADATOS_INTENTS" ] && [ -d "$METADATOS_INTENTS" ]; then
    rm -rf "$APP/Contents/Resources/Metadata.appintents"
    cp -R "$METADATOS_INTENTS" "$APP/Contents/Resources/Metadata.appintents"
fi
cp "$BIN" "$APP/Contents/MacOS/Brida"
chmod 755 "$APP/Contents/MacOS/Brida"

# La puerta es un helper del bundle y se firma con la misma identidad y opciones.
mkdir -p "$APP/Contents/Helpers"
if ! cp "$BRIDA_RUST_BINARIO" "$APP/Contents/Helpers/brida"; then
    echo "error: no se pudo copiar la puerta Rust a Contents/Helpers/brida" >&2
    exit 1
fi
chmod 755 "$APP/Contents/Helpers/brida"
if [ ! -x "$APP/Contents/Helpers/brida" ]; then
    echo "error: el helper Contents/Helpers/brida falta o no es ejecutable; se cancela el empaquetado" >&2
    exit 1
fi

if [ -n "$TERMINAL_PIEZAS" ]; then
    mkdir -p "$APP/Contents/Frameworks"
    if ! cp "$TERMINAL_PIEZAS/brida-terminal-sesion" "$APP/Contents/Helpers/" || \
            ! cp "$TERMINAL_PIEZAS/libbrida_terminal.dylib" "$APP/Contents/Frameworks/"; then
        echo "error: no se pudo incluir el terminal en la App" >&2
        exit 1
    fi
fi

# El firmador de operador se firma con la misma identidad y opciones que brida
# mediante firma-bundle.sh, que recorre todos los Mach-O antes de sellar la App.
if ! cp "$OPERADOR_BUILD/gestor-operador" "$APP/Contents/Helpers/gestor-operador" || \
        ! cp "$OPERADOR_BUILD/gestor-operador.manifest.json" \
            "$APP/Contents/Resources/gestor-operador.manifest.json"; then
    echo "error: no se pudo incluir el firmador de operador y su manifiesto" >&2
    exit 1
fi
chmod 755 "$APP/Contents/Helpers/gestor-operador"
chmod 644 "$APP/Contents/Resources/gestor-operador.manifest.json"
if [ ! -x "$APP/Contents/Helpers/gestor-operador" ] || \
        [ ! -s "$APP/Contents/Resources/gestor-operador.manifest.json" ]; then
    echo "error: el firmador de operador o su manifiesto no está completo" >&2
    exit 1
fi
if ! /usr/bin/install -m 755 "$NAVEGADOR_BUILD/brida-navegador" "$APP/Contents/Helpers/brida-navegador"; then
    echo "error: no se pudo incluir el navegador de búsquedas en la App" >&2
    exit 1
fi

# Servidor MCP de Brida: va dentro de la app, firmado con ella, y no en
# Application Support, que cualquier proceso del usuario puede escribir.
MCP_PAQUETE="$(cd -- "$(dirname -- "$0")" && pwd -P)/mcp/brida_mcp"
if [ -d "$MCP_PAQUETE" ]; then
    rm -rf "$APP/Contents/Resources/brida_mcp"
    # Con -L: `cantidades.py`, `nombres_modelo.py`, `relojes.py` y `texto_ajeno.py` son enlaces a los del servicio, y en la app
    # van los archivos.
    rsync -aL --exclude __pycache__ "$MCP_PAQUETE" "$APP/Contents/Resources/"
fi

# Python del control: el único que usan las órdenes de backend/bin (backend/python-control lo busca aquí).
# Lo fija App/python/interprete.json y se firma con la app, como el resto de su código.
sh "$ROOT/python/preparar.sh" "$APP/Contents/Resources/python"
# uv y el auxiliar de acceso a los discos: con ellos, instalar un motor o registrar las tareas en segundo plano no
# exige Homebrew ni las herramientas de Xcode.
sh "$ROOT/herramientas/preparar.sh" "$APP/Contents/Resources/herramientas" \
    "$APP/Contents/Resources/python/bin/python3" "$BUNDLE_ID"
cp "$ROOT/../LICENSE" "$ROOT/../NOTICE" "$APP/Contents/Resources/"
# Lo que cuenta de sí misma la primera vez que se abre: va dentro para que esté firmado y en los tres idiomas.
mkdir -p "$APP/Contents/Resources/Novedades"
cp "$ROOT/novedades/"*.md "$APP/Contents/Resources/Novedades/"
/usr/bin/python3 -I -B "$ROOT/scripts/licencias.py" texto "$APP/Contents/Resources/LICENCIAS-DE-TERCEROS.txt" || exit 1
/usr/bin/python3 -I -B "$ROOT/scripts/licencias.py" sbom "$APP/Contents/Resources/sbom.cdx.json" --version "$VERSION" || exit 1

# Backend Python canónico dentro del bundle de la app (firmado con ella). Así la
# app no depende de `~/.local` para arrancar ni ejecutar `modelos-control`.
if [ -d "$BACKEND_ORIGEN/gestor_modelos" ] && [ -x "$BACKEND_ORIGEN/bin/modelos-control" ]; then
    rm -rf "$APP/Contents/Resources/backend"
    mkdir -p "$APP/Contents/Resources/backend"
    # Solo se excluye lo que el código de producción NO importa. `pruebas_pesadas.py` es producción
    # (la app invoca «avisos reintentar» y el vigilante lanza su pasada): va en el bundle.
    # De `rust/` la app solo usa el camino de vuelta de la puerta; lo demás es código fuente y pruebas.
    rsync -a \
        --exclude '/python-desarrollo.sh' --exclude '/tmp' \
        --include '/rust/' --include '/rust/herramientas/' --include '/rust/herramientas/original' \
        --exclude '/rust/**' --exclude '/terminal' \
        --exclude __pycache__ --exclude '*.pyc' --exclude '*.pyo' \
        --exclude '*.antes-*' --exclude '.DS_Store' \
        --include 'gestor_modelos/fixtures_prueba/' \
        --include 'gestor_modelos/fixtures_prueba/splash-735/***' \
        --exclude 'gestor_modelos/fixtures_prueba/*' \
        --exclude 'pruebas' --exclude 'fixtures_prueba' \
        --exclude 'suite_pruebas.py' --exclude 'guarda_pruebas.py' \
        --exclude 'pyproject.toml' --exclude '_build_backend.py' \
        --exclude 'LICENSE' --exclude 'NOTICE' \
        --exclude 'dist' --exclude 'build' --exclude '*.egg-info' \
        "$BACKEND_ORIGEN/" "$APP/Contents/Resources/backend/"
    for pieza_backend in backend/python-control backend/rust/herramientas/original \
                         backend/bin/modelos-control backend/bin/mcode-servidor \
                         backend/gestor_modelos/app_api.py backend/gestor_modelos/motores.json \
                         backend/gestor_modelos/fixtures_prueba/splash-735/manifest.json; do
        if [ ! -e "$APP/Contents/Resources/$pieza_backend" ]; then
            echo "error: falta $pieza_backend en el backend empaquetado" >&2
            exit 1
        fi
    done
    echo "==> Backend canónico incrustado en Contents/Resources/backend"
    # La build de captura debe usar el paquete gestor_modelos que trae dentro, no el de ~/.local/lib
    # (otra versión instalada) ni uno inexistente con HOME aislado. Solo se toca la copia de esta
    # build; la instalación de Brida y el resto de bundles no cambian.
    case "$BUNDLE_ID" in
        "$BRIDA_IDENTIFICADOR.capturas-"*)
            "$APP/Contents/Resources/python/bin/python3" -I - "$APP/Contents/Resources/backend/bin/modelos-control" <<'PY_CAPTURA'
import sys
ruta = sys.argv[1]
with open(ruta, encoding="utf-8") as f:
    lineas = f.readlines()
indices = [i for i, l in enumerate(lineas) if l.startswith("from __future__ import")]
if not lineas or not lineas[0].startswith("#!") or "GESTOR_LIB" in "".join(lineas[:3]) or len(indices) != 1:
    sys.exit("error: la copia de captura de modelos-control no tiene la forma esperada")
fijado = ('import os as _os; _os.environ["GESTOR_LIB"] = _os.path.dirname(_os.path.dirname('
          '_os.path.realpath(__file__)))  # build de captura: paquete propio del backend incrustado\n')
# Después de `from __future__` (debe ir primero) y antes de que se calcule LIB.
lineas.insert(indices[0] + 1, fijado)
with open(ruta, "w", encoding="utf-8") as f:
    f.writelines(lineas)
PY_CAPTURA
            echo "==> Build de captura: modelos-control fija GESTOR_LIB al backend incrustado"
            ;;
    esac
else
    echo "error: falta el backend en $BACKEND_ORIGEN (se espera gestor_modelos/ y bin/modelos-control ejecutables)" >&2
    exit 1
fi

# SwiftPM entrega frameworks binarios de dos maneras según la versión del
# toolchain: en PackageFrameworks/ o junto al ejecutable en Products/<config>/.
# Ambos orígenes se inspeccionan para que el bundle sea portable.
PRODUCT_DIR="$(dirname "$BIN")"
FRAMEWORKS_DESTINO="$APP/Contents/Frameworks"
mkdir -p "$FRAMEWORKS_DESTINO"
for directorio_frameworks in "$PRODUCT_DIR/PackageFrameworks" "$PRODUCT_DIR"; do
    [ -d "$directorio_frameworks" ] || continue
    for framework in "$directorio_frameworks"/*.framework; do
        [ -d "$framework" ] || continue
        nombre_framework="${framework##*/}"
        destino_framework="$FRAMEWORKS_DESTINO/$nombre_framework"
        if [ ! -d "$destino_framework" ]; then
            ditto "$framework" "$destino_framework"
        fi
    done
done

# El ejecutable SwiftPM conserva un rpath al directorio de compilación, que no
# existe fuera de esta máquina. Se sustituye por la ubicación dentro del bundle.
BIN_BUNDLE="$APP/Contents/MacOS/Brida"
RPATH_SWIFTPM="$PRODUCT_DIR/PackageFrameworks"
if brida_developer_tool otool -l "$BIN_BUNDLE" | awk '/cmd LC_RPATH/ { getline; getline; if ($1 == "path") print $2; }' \
        | grep -Fqx "$RPATH_SWIFTPM"; then
    brida_developer_tool install_name_tool -delete_rpath "$RPATH_SWIFTPM" "$BIN_BUNDLE"
fi
if ! brida_developer_tool otool -l "$BIN_BUNDLE" | grep -Fq '@executable_path/../Frameworks'; then
    brida_developer_tool install_name_tool -add_rpath '@executable_path/../Frameworks' "$BIN_BUNDLE"
fi

# No se permite publicar referencias @rpath a frameworks que no estén dentro
# del bundle: macOS no puede arrancar la app si el framework solo existe en
# Products/<config> o en la caché local de SwiftPM.
REFERENCIAS_FRAMEWORKS="$EMPAQUETAR_TMP/frameworks-referidos.txt"
brida_developer_tool otool -L "$BIN_BUNDLE" > "$EMPAQUETAR_TMP/enlaces-binario.txt"
awk '
    $1 ~ /^@rpath/ && index($1, ".framework/") > 0 {
        referencia = substr($1, 8)
        separador = index(referencia, "/")
        if (separador > 0) print substr(referencia, 1, separador - 1)
    }
' "$EMPAQUETAR_TMP/enlaces-binario.txt" > "$EMPAQUETAR_TMP/frameworks-referidos-sin-orden.txt"
sort -u "$EMPAQUETAR_TMP/frameworks-referidos-sin-orden.txt" > "$REFERENCIAS_FRAMEWORKS"
while IFS= read -r nombre_framework; do
    [ -n "$nombre_framework" ] || continue
    if [ ! -d "$FRAMEWORKS_DESTINO/$nombre_framework" ]; then
        echo "error: el ejecutable referencia @rpath/$nombre_framework pero no está incrustado en Contents/Frameworks." >&2
        exit 1
    fi
done < "$REFERENCIAS_FRAMEWORKS"

# Logotipos de proveedores: se copian en Resources/Logos, donde los busca
# LogoProveedor. El bundle de recursos de SwiftPM se conserva también en
# Resources por si otra pieza lo necesita; nunca junto al ejecutable, porque
# el accessor `Bundle.module` de un executable target no lo encuentra ahí.
RECURSOS="$(dirname "$BIN")/GestorModelos_GestorModelos.bundle"
# Los módulos que la app enlaza traen sus textos. Su `Bundle.module` los busca en
# Contents/Resources: sin el de GestorModelosCore la app se cierra al primer plural, y
# sin el de BarraBrida, al abrir Ajustes («unable to find bundle named …»).
for modulo in GestorModelosCore BarraBrida; do
    recursos_modulo="$(dirname "$BIN")/GestorModelos_$modulo.bundle"
    if [ -d "$recursos_modulo" ]; then
        rm -rf "$APP/Contents/Resources/GestorModelos_$modulo.bundle"
        cp -R "$recursos_modulo" "$APP/Contents/Resources/"
    fi
done
# RifeMetal trae dos paquetes de recursos, los pesos y los shaders: si falta uno, la app
# se cierra al suavizar un vídeo.
for paquete_rife in RifeMetal_RifeMetal.bundle RifeMetal_RifeMetalCore.bundle; do
    if [ -d "$(dirname "$BIN")/$paquete_rife" ]; then
        rm -rf "$APP/Contents/Resources/$paquete_rife"
        cp -R "$(dirname "$BIN")/$paquete_rife" "$APP/Contents/Resources/$paquete_rife"
    fi
done
if [ -d "$RECURSOS" ]; then
    rm -rf "$APP/Contents/Resources/GestorModelos_GestorModelos.bundle"
    cp -R "$RECURSOS" "$APP/Contents/Resources/GestorModelos_GestorModelos.bundle"
    # Fixtures de captura. SwiftPM procesa `Resources` y aplana los
    # subdirectorios, pero el código las busca por subcarpeta con
    # `Bundle.module.url(…, subdirectory:)`; sin esta copia, las capturas de
    # Estudio salen con «No se pudo leer la fixture». Se copian del árbol, que
    # es la fuente de verdad, y se verifican justo abajo. Solo van en los
    # bundles de pruebas y captura: la app de producto no lleva ninguna fixture
    # de demostración.
    if [ "$ES_PRUEBAS" -eq 1 ] || [ "$ES_CAPTURA" -eq 1 ]; then
        for capturas in CapturasFichas CapturasCapacidad CapturasEstudio; do
            if [ -d "$ROOT/Sources/GestorModelos/Resources/$capturas" ]; then
                rm -rf "$APP/Contents/Resources/GestorModelos_GestorModelos.bundle/Contents/Resources/$capturas"
                cp -R "$ROOT/Sources/GestorModelos/Resources/$capturas" \
                      "$APP/Contents/Resources/GestorModelos_GestorModelos.bundle/Contents/Resources/$capturas"
            fi
        done
    fi
    mkdir -p "$APP/Contents/Resources/Logos"
    cp "$RECURSOS/Contents/Resources/"*.png "$APP/Contents/Resources/Logos/"
    # Letras de la marca y de cada estilo con sus licencias SIL OFL 1.1, y los shaders del fondo compilados por SwiftPM (default.metallib).
    mkdir -p "$APP/Contents/Resources/Fuentes"
    cp "$RECURSOS/Contents/Resources/"*.ttf "$RECURSOS/Contents/Resources/"*.otf \
       "$RECURSOS/Contents/Resources/"*-OFL.txt "$APP/Contents/Resources/Fuentes/"
    cp "$RECURSOS/Contents/Resources/default.metallib" "$APP/Contents/Resources/"
    # El catálogo compilado por SwiftPM trae AccentColor. Debe vivir en el
    # bundle principal para que AppKit lo encuentre como acento de la app.
    if [ -f "$RECURSOS/Contents/Resources/Assets.car" ]; then
        cp "$RECURSOS/Contents/Resources/Assets.car" "$APP/Contents/Resources/Assets.car"
    fi
    # Iconos de pixelarticons (MIT) con su licencia, y los juegos dibujados para Brida.
    mkdir -p "$APP/Contents/Resources/Iconos"
    cp "$RECURSOS/Contents/Resources/"px-*.svg "$RECURSOS/Contents/Resources/"brida-*.svg \
       "$RECURSOS/Contents/Resources/"iconos-*.json \
       "$RECURSOS/Contents/Resources/pixelarticons-LICENSE.txt" \
       "$APP/Contents/Resources/Iconos/"
fi

# Manual integrado y libro de Ayuda de macOS. MANUAL.md es la única fuente. El
# propio binario escribe Brida.help antes de firmar (si se generara después, la
# firma quedaría invalidada) y `hiutil` construye el índice que consulta el
# buscador del menú Ayuda.
MANUAL_ORIGEN="$ROOT/../docs/MANUAL.es.md"
if [ ! -f "$MANUAL_ORIGEN" ]; then
    MANUAL_ORIGEN="${BRIDA_APP_ROOT%/}/../docs/MANUAL.es.md"
    if [ -f "$MANUAL_ORIGEN" ]; then
        echo "==> Manual tomado del checkout base: $MANUAL_ORIGEN"
    fi
fi
if [ ! -f "$MANUAL_ORIGEN" ]; then
    echo "error: no se encontró docs/MANUAL.es.md junto a App/ ni en BRIDA_APP_ROOT/.. ($BRIDA_APP_ROOT)" >&2
    exit 1
fi
cp "$MANUAL_ORIGEN" "$APP/Contents/Resources/MANUAL.md"
# El generador de la Ayuda busca las traducciones junto al español, como MANUAL.<idioma>.md.
MANUALES="$(/usr/bin/mktemp -d "$EMPAQUETAR_TMP/manuales.XXXXXX")"
cp "$MANUAL_ORIGEN" "$MANUALES/MANUAL.md"
for idioma in en zh-Hans; do
    mkdir -p "$APP/Contents/Resources/$idioma.lproj"
    # El inglés es el que no lleva idioma en el nombre.
    traducido="${MANUAL_ORIGEN%.es.md}$([ "$idioma" = en ] || echo ".$idioma").md"
    cp "$traducido" "$APP/Contents/Resources/$idioma.lproj/MANUAL.md"
    cp "$traducido" "$MANUALES/MANUAL.$idioma.md"
done
AYUDA_DIR="$APP/Contents/Resources/Brida.help"
rm -rf "$AYUDA_DIR"
"$BIN" --generar-ayuda="$AYUDA_DIR" --manual="$MANUALES/MANUAL.md"
rm -rf "$MANUALES"
if [ ! -f "$AYUDA_DIR/Contents/Info.plist" ]; then
    echo "error: el generador no escribió $AYUDA_DIR/Contents/Info.plist" >&2
    exit 1
fi
if ! command -v hiutil >/dev/null 2>&1; then
    echo "error: falta hiutil; el buscador de Ayuda no tendría índice" >&2
    exit 1
fi
for idioma in es en zh-Hans; do
    if ! hiutil -Caf "$AYUDA_DIR/Contents/Resources/$idioma.lproj/search.helpindex" \
            "$AYUDA_DIR/Contents/Resources/$idioma.lproj" >/dev/null 2>&1; then
        echo "error: hiutil no pudo indexar el libro de Ayuda ($idioma)" >&2
        exit 1
    fi
done
for necesario in Fuentes/OpenTUIMono-Regular.ttf Fuentes/Inter-Regular.ttf Fuentes/DepartureMono-Regular.otf \
                 Fuentes/OpenTUIMono-OFL.txt Fuentes/Inter-OFL.txt Fuentes/DepartureMono-OFL.txt \
                 Iconos/pixelarticons-LICENSE.txt Iconos/px-home.svg default.metallib \
                 Fuentes/BridaHanken-Regular.ttf Fuentes/BridaHanken-OFL.txt \
                 Iconos/iconos-linea.json Iconos/iconos-solido.json Iconos/iconos-duotono.json Iconos/iconos-mano.json \
                 GestorModelos_GestorModelosCore.bundle GestorModelos_BarraBrida.bundle \
                 RifeMetal_RifeMetal.bundle/Contents/Resources/rife-v4.25.rmw \
                 RifeMetal_RifeMetalCore.bundle/Contents/Resources/default.metallib \
                 MANUAL.md Brida.help/Contents/Info.plist \
                 Brida.help/Contents/Resources/es.lproj/index.html \
                 Brida.help/Contents/Resources/es.lproj/search.helpindex \
                 Brida.help/Contents/Resources/en.lproj/index.html \
                 Brida.help/Contents/Resources/en.lproj/search.helpindex \
                 Brida.help/Contents/Resources/zh-Hans.lproj/index.html \
                 Brida.help/Contents/Resources/zh-Hans.lproj/search.helpindex \
                 en.lproj/MANUAL.md zh-Hans.lproj/MANUAL.md; do
    if [ ! -e "$APP/Contents/Resources/$necesario" ]; then
        echo "error: falta $necesario en el bundle" >&2
        exit 1
    fi
done
if [ "$ES_PRUEBAS" -eq 1 ] || [ "$ES_CAPTURA" -eq 1 ]; then
    for necesario in CapturasEstudio/generar_recursos_real.json \
                     CapturasEstudio/componentes_preparado_real.json \
                     CapturasFichas/captura-hf-ficha-qwen3-8b-gguf.json \
                     CapturasCapacidad/capacidad.json; do
        if [ ! -e "$APP/Contents/Resources/GestorModelos_GestorModelos.bundle/Contents/Resources/$necesario" ]; then
            echo "error: falta Capturas $necesario en el bundle" >&2
            exit 1
        fi
    done
fi

# Icono de marca de Brida. Con ICONO=<tema>, el .icns de esa variante ocupa su
# lugar y Info.plist lo declara.
if [ -n "$ICONO" ]; then
    cp "$MARCA/variantes/$ICONO/Brida-$ICONO.icns" "$APP/Contents/Resources/Brida.icns"
else
    cp "$MARCA/Brida.icns" "$APP/Contents/Resources/Brida.icns"
fi
# PNG de 512 px de cada variante: el cambio de icono del Dock en vivo los lee
# de Resources/IconosDock (IconoDock.swift).
mkdir -p "$APP/Contents/Resources/IconosDock"
cp "$MARCA"/variantes/*/Brida-*-512.png "$APP/Contents/Resources/IconosDock/"
# Colección de iconos de la app: manifiesto, un PNG de 512 px por icono y sus
# miniaturas, en Resources/IconosColeccion (IconosColeccion.swift). Si la marca
# todavía no trae colección, el script deja el manifiesto vacío.
/usr/bin/python3 -I -B "$ROOT/scripts/iconos-coleccion.py" preparar \
    --marca "$MARCA_RAIZ" --destino "$APP/Contents/Resources/IconosColeccion" || exit 1
VARIANTE_PLIST=""
if [ -n "$ICONO" ]; then
    VARIANTE_PLIST="    <key>BridaIconoVariante</key>
    <string>$ICONO</string>"
fi
if [ -n "$BRIDA_PUBLICACION_REPOSITORIO" ]; then
    VARIANTE_PLIST="$VARIANTE_PLIST
    <key>BridaPublicacionesRepositorio</key>
    <string>$BRIDA_PUBLICACION_REPOSITORIO</string>
    <key>BridaPublicacionesClavePublica</key>
    <string>$BRIDA_PUBLICACION_CLAVE</string>"
fi
if [ -n "${BRIDA_PRUEBA_SERVIDOR:-}" ]; then
    VARIANTE_PLIST="$VARIANTE_PLIST
    <key>BridaPruebaActualizacion</key>
    <dict>
        <key>servidor</key>
        <string>$BRIDA_PRUEBA_SERVIDOR</string>
        <key>reposo</key>
        <integer>${BRIDA_PRUEBA_REPOSO:-600}</integer>
    </dict>"
fi

# Recursos oficiales de marca: la firma para «Acerca de» y a una tinta para la
# barra superior, el símbolo de los iconos de cada estilo y el icono tintado.
mkdir -p "$APP/Contents/Resources/Marca"
cp "$MARCA_RAIZ/logo/Brida-wordmark.svg" \
   "$MARCA_RAIZ/logo/Brida-wordmark-inverso.svg" \
   "$MARCA_RAIZ/logo/Brida-wordmark-mono.svg" \
   "$MARCA_RAIZ/logo/Brida-simbolo-mono.svg" \
   "$APP/Contents/Resources/Marca/"
cp "$MARCA/Brida-icono-tintado-claro.png" \
   "$MARCA/Brida-icono-tintado-oscuro.png" \
   "$APP/Contents/Resources/Marca/"

# «Trabajar aquí con Brida» en el Finder: solo si esta copia lleva el terminal.
SERVICIO_TRABAJAR=""
if [ -n "$TERMINAL_PIEZAS" ]; then
    SERVICIO_TRABAJAR="        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Trabajar aquí con Brida</string>
            </dict>
            <key>NSMessage</key>
            <string>trabajarAqui</string>
            <key>NSPortName</key>
            <string>${BUNDLE_ID}</string>
            <key>NSSendFileTypes</key>
            <array>
                <string>public.folder</string>
            </array>
            <key>NSRestricted</key>
            <false/>
        </dict>"
fi
cat > "$APP/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>Brida</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <!-- El de la app instalada, también en sus copias: IdentidadBrida en la app e identidad.py en el backend. -->
    <key>BridaIdentificador</key>
    <string>$BRIDA_IDENTIFICADOR</string>
    <key>CFBundleName</key>
    <string>Brida</string>
    <key>CFBundleDisplayName</key>
    <string>Brida</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>es</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>es</string>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleIconFile</key>
    <string>Brida.icns</string>
    <key>NSAccentColorName</key>
    <string>AccentColor</string>
    <key>CFBundleHelpBookFolder</key>
    <string>Brida.help</string>
    <key>CFBundleHelpBookName</key>
    <string>Ayuda de Brida</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>$LS_MIN</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <!-- El binario trae el modo auxiliar del ancla v2 (AnclaFirmaBrida.version y
         firmas.VERSION_ANCLA); el backend no ejecuta una Brida sin esta marca. -->
    <key>BridaAnclaFirma</key>
    <integer>2</integer>
    <!-- Con qué identidad se firma este paquete: IdentidadSelladaBrida en la app y rutas.identidad_firma en el backend. -->
    <key>BridaIdentidadFirma</key>
    <dict>
        <key>tipo</key>
        <string>$IDENTIDAD_TIPO</string>
        <key>valor</key>
        <string>$IDENTIDAD_VALOR</string>
    </dict>
    <key>NSMicrophoneUsageDescription</key>
    <string>Brida usa el micrófono para transcribir voz durante la sesión que inicias.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Brida se conecta a otros dispositivos de tu red local cuando usas un almacenamiento compartido o un motor remoto que has configurado.</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Archivo de modelo (.gguf)</string>
            <key>CFBundleTypeIdentifier</key>
            <string>$BRIDA_IDENTIFICADOR.modelo-gguf</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>gguf</string>
            </array>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Archivo de modelo (.safetensors)</string>
            <key>CFBundleTypeIdentifier</key>
            <string>$BRIDA_IDENTIFICADOR.modelo-safetensors</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>safetensors</string>
            </array>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Carpeta de modelo MLX</string>
            <key>CFBundleTypeIdentifier</key>
            <string>$BRIDA_IDENTIFICADOR.carpeta-mlx</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
            </array>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
        </dict>
    </array>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Enviar a Brida</string>
            </dict>
            <key>NSMessage</key>
            <string>enviarABrida</string>
            <key>NSPortName</key>
            <string>${BUNDLE_ID}</string>
            <key>NSSendFileTypes</key>
            <array>
                <string>public.item</string>
            </array>
            <key>NSRestricted</key>
            <false/>
        </dict>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Abrir en el Estudio</string>
            </dict>
            <key>NSMessage</key>
            <string>abrirEnElEstudio</string>
            <key>NSPortName</key>
            <string>${BUNDLE_ID}</string>
            <key>NSSendFileTypes</key>
            <array>
                <string>public.image</string>
                <string>public.movie</string>
                <string>public.audio</string>
            </array>
            <key>NSRestricted</key>
            <false/>
        </dict>
$SERVICIO_TRABAJAR
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>$BRIDA_IDENTIFICADOR.brida</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>brida</string>
            </array>
        </dict>
    </array>
$VARIANTE_PLIST
</dict>
</plist>
PLIST

# Localización del bundle: sin ella macOS pinta los menús del sistema en inglés («Undo», «Redo») y Atajos y Siri
# enseñan las acciones solo en español. Las frases van en el bundle principal, que es donde las busca macOS.
MICROFONO_en="Brida uses the microphone to transcribe your voice during the session you start."
RED_en="Brida connects to other devices on your local network when you use shared storage or a remote engine you have set up."
MICROFONO_zh="在你启动的会话期间，Brida 使用麦克风转录语音。"
RED_zh="当你使用共享存储或已配置的远程引擎时，Brida 会连接本地网络中的其他设备。"
for idioma in es en zh-Hans; do
    destino_idioma="$APP/Contents/Resources/$idioma.lproj"
    mkdir -p "$destino_idioma"
    {
        printf '%s\n' '"CFBundleName" = "Brida";' '"CFBundleDisplayName" = "Brida";'
        case "$idioma" in
            en) printf '"NSMicrophoneUsageDescription" = "%s";\n"NSLocalNetworkUsageDescription" = "%s";\n' \
                    "$MICROFONO_en" "$RED_en" ;;
            zh-Hans) printf '"NSMicrophoneUsageDescription" = "%s";\n"NSLocalNetworkUsageDescription" = "%s";\n' \
                    "$MICROFONO_zh" "$RED_zh" ;;
        esac
    } > "$destino_idioma/InfoPlist.strings"
    # El menú Servicios del Finder busca aquí el nombre de cada servicio en el idioma de macOS.
    case "$idioma" in
        en) printf '"Enviar a Brida" = "Send to Brida";\n"Abrir en el Estudio" = "Open in Studio";\n"Trabajar aquí con Brida" = "Work Here with Brida";\n' \
                > "$destino_idioma/ServicesMenu.strings" ;;
        zh-Hans) printf '"Enviar a Brida" = "发送到 Brida";\n"Abrir en el Estudio" = "在工作室中打开";\n"Trabajar aquí con Brida" = "用 Brida 在此工作";\n' \
                > "$destino_idioma/ServicesMenu.strings" ;;
    esac
    for tabla in AppShortcuts Intents; do
        cp "$RECURSOS/Contents/Resources/$idioma.lproj/$tabla.strings" "$destino_idioma/$tabla.strings"
    done
done
PLISTBUDDY=/usr/libexec/PlistBuddy
if [ "$("$PLISTBUDDY" -c 'Print :CFBundleDevelopmentRegion' "$APP/Contents/Info.plist" 2>/dev/null)" != "es" ] \
   || [ "$("$PLISTBUDDY" -c 'Print :CFBundleLocalizations' "$APP/Contents/Info.plist" 2>/dev/null | xargs)" \
        != "Array { es en zh-Hans }" ]; then
    echo "error: el bundle no declara sus tres idiomas (CFBundleDevelopmentRegion y CFBundleLocalizations)." >&2
    exit 1
fi

printf 'APPL????' > "$APP/Contents/PkgInfo"

# WidgetKit se registra como extensión XPC dentro de la app; Xcode proporciona
# el entrypoint real de extensión y sus metadatos. Se firma antes del contenedor.
APPEX="$APP/Contents/PlugIns/BridaWidget.appex"
mkdir -p "$(dirname "$APPEX")"
ditto "$WIDGET_PRODUCT" "$APPEX"
ditto "$SHARE_PRODUCT" "$APP/Contents/PlugIns/BridaCompartir.appex"
# El widget lleva la letra del estilo elegido y no puede leer las de la app: viajan las de los rótulos y la lectura, con
# su licencia. Las que solo usan los títulos grandes no hacen falta.
mkdir -p "$APPEX/Contents/Resources/Fuentes"
for fuente in "$APP/Contents/Resources/Fuentes/"*; do
    case "$(basename "$fuente")" in
        *-Display*.ttf|*-Black.ttf|*-Light.ttf|BridaGloock-*|BridaVT323-*|DepartureMono-*) ;;
        *) cp "$fuente" "$APPEX/Contents/Resources/Fuentes/" ;;
    esac
done
for fuente in OpenTUIMono-Regular.ttf Inter-Regular.ttf BridaHanken-Medium.ttf; do
    if [ ! -f "$APPEX/Contents/Resources/Fuentes/$fuente" ]; then
        echo "error: falta la fuente $fuente para el widget" >&2
        exit 1
    fi
done

# Ayudante de la barra superior: una app LSUIElement dentro de LoginItems.
# Se arma y se firma antes que la app contenedora. Comparte las fuentes de la
# marca y lleva los bundles de recursos de sus tres módulos.
HELPER_BIN="$(dirname "$BIN")/BridaBarra"
if [ ! -x "$HELPER_BIN" ]; then
    echo "error: no se compiló el ayudante de la barra en $HELPER_BIN" >&2
    exit 1
fi
AYUDANTE="$APP/Contents/Library/LoginItems/BridaBarra.app"
mkdir -p "$AYUDANTE/Contents/MacOS" "$AYUDANTE/Contents/Resources/Fuentes"
cp "$HELPER_BIN" "$AYUDANTE/Contents/MacOS/BridaBarra"
chmod 755 "$AYUDANTE/Contents/MacOS/BridaBarra"
for fuente in OpenTUIMono-Regular.ttf OpenTUIMono-OFL.txt Inter-Regular.ttf Inter-OFL.txt; do
    cp "$APP/Contents/Resources/Fuentes/$fuente" "$AYUDANTE/Contents/Resources/Fuentes/"
done
# Cada módulo con textos propios busca su bundle en Resources y se cierra si no
# está: al ayudante le hacen falta el del núcleo, el del panel y el suyo.
for modulo in GestorModelosCore BarraBrida BridaBarra; do
    recursos_modulo="$(dirname "$BIN")/GestorModelos_$modulo.bundle"
    if [ ! -d "$recursos_modulo" ]; then
        echo "error: falta $recursos_modulo; la barra se cerraría al abrir su panel" >&2
        exit 1
    fi
    cp -R "$recursos_modulo" "$AYUDANTE/Contents/Resources/"
done
cp "$APP/Contents/Resources/Brida.icns" "$AYUDANTE/Contents/Resources/Brida.icns"
cat > "$AYUDANTE/Contents/Info.plist" << PLIST_BARRA
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>BridaBarra</string>
    <key>CFBundleIdentifier</key>
    <string>$BARRA_ID</string>
    <key>BridaIdentificador</key>
    <string>$BRIDA_IDENTIFICADOR</string>
    <key>CFBundleName</key>
    <string>Brida</string>
    <key>CFBundleDisplayName</key>
    <string>Brida</string>
    <key>CFBundleIconFile</key>
    <string>Brida.icns</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>$LS_MIN</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMultipleInstancesProhibited</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleDevelopmentRegion</key>
    <string>es</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>es</string>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Brida recibe el sonido de las apps a las que les cambias el volumen para ponerlo como tú elijas. Solo lo guarda si grabas la pantalla con sonido.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Brida graba tu voz con la pantalla cuando enciendes el micrófono en «Grabar la pantalla».</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Brida busca instaladores y mide lo que ocupa esta carpeta cuando se lo pides. No abre tus archivos.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Brida busca instaladores y mide lo que ocupa esta carpeta cuando se lo pides. No abre tus archivos.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Brida mide lo que ocupa esta carpeta cuando entras en ella desde «Discos». No abre tus archivos.</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>Brida mide lo que ocupa este disco cuando se lo pides. No abre tus archivos.</string>
    <key>NSNetworkVolumesUsageDescription</key>
    <string>Brida mide lo que ocupa este disco de red cuando se lo pides. No abre tus archivos.</string>
</dict>
</plist>
PLIST_BARRA
# macOS busca la frase del permiso en el idioma de la persona dentro del propio ayudante.
for idioma in es en zh-Hans; do
    mkdir -p "$AYUDANTE/Contents/Resources/$idioma.lproj"
    case "$idioma" in
        es) printf '"CFBundleName" = "Brida";\n' ;;
        en) cat << 'FRASES' ;;
"NSAudioCaptureUsageDescription" = "Brida receives the sound of the apps whose volume you change so it can play it the way you choose. It’s only saved if you record the screen with sound.";
"NSMicrophoneUsageDescription" = "Brida records your voice with the screen when you turn on the microphone in Screen Recording.";
"NSDownloadsFolderUsageDescription" = "Brida looks for installers and measures how much this folder takes when you ask it to. It doesn’t open your files.";
"NSDesktopFolderUsageDescription" = "Brida looks for installers and measures how much this folder takes when you ask it to. It doesn’t open your files.";
"NSDocumentsFolderUsageDescription" = "Brida measures how much this folder takes when you open it from Disks. It doesn’t open your files.";
"NSRemovableVolumesUsageDescription" = "Brida measures how much this disk takes when you ask it to. It doesn’t open your files.";
"NSNetworkVolumesUsageDescription" = "Brida measures how much this network disk takes when you ask it to. It doesn’t open your files.";
FRASES
        zh-Hans) cat << 'FRASES' ;;
"NSAudioCaptureUsageDescription" = "Brida 会接收你调节了音量的 App 的声音，并按你选择的音量播放。仅在你录制屏幕声音时才会保存。";
"NSMicrophoneUsageDescription" = "在“屏幕录制”中打开麦克风后，Brida 会将你的声音与屏幕一起录制。";
"NSDownloadsFolderUsageDescription" = "Brida 会在你要求时查找安装包并测量此文件夹的大小。不会打开你的文件。";
"NSDesktopFolderUsageDescription" = "Brida 会在你要求时查找安装包并测量此文件夹的大小。不会打开你的文件。";
"NSDocumentsFolderUsageDescription" = "从“磁盘”中打开此文件夹时，Brida 会测量其大小。不会打开你的文件。";
"NSRemovableVolumesUsageDescription" = "Brida 会在你要求时测量此磁盘的占用。不会打开你的文件。";
"NSNetworkVolumesUsageDescription" = "Brida 会在你要求时测量此网络磁盘的占用。不会打开你的文件。";
FRASES
    esac > "$AYUDANTE/Contents/Resources/$idioma.lproj/InfoPlist.strings"
done
printf 'APPL????' > "$AYUDANTE/Contents/PkgInfo"

# Los símbolos de depuración y los .air intermedios de Metal guardan la ruta del código fuente, y con ella el nombre de
# la cuenta de quien compila. La app no los usa.
find "$APP" -name '*.air' -type f -delete
for ejecutable in "$APP/Contents/MacOS/Brida" "$AYUDANTE/Contents/MacOS/BridaBarra" \
                  "$APP/Contents/PlugIns/BridaWidget.appex/Contents/MacOS/BridaWidget" \
                  "$APP/Contents/PlugIns/BridaCompartir.appex/Contents/MacOS/BridaCompartir"; do
    /usr/bin/xcrun strip -S "$ejecutable" || exit 1
done
# En los ejecutores de GitHub, la cuenta es la misma con la que se compilan allí muchas piezas ajenas: se busca la carpeta del proyecto.
RUTA_PROPIA="$HOME/"
[ "$HOME" != /Users/runner ] || RUTA_PROPIA="${ROOT%/*}/"
if [ "$CONFIG" = release ] && CON_RUTA="$(LC_ALL=C /usr/bin/grep -rlF "$RUTA_PROPIA" "$APP")"; then
    echo "error: la app lleva rutas de este Mac en:" >&2
    printf '%s\n' "$CON_RUTA" | sed "s#^$APP/#  #" >&2
    exit 1
fi

# Nada viaja sin su licencia: se contrasta el paquete montado, no lo que se esperaba montar.
/usr/bin/python3 -I -B "$ROOT/scripts/licencias.py" verificar-app "$APP" || exit 1

# Versiones iguales y huellas de app, backend y MCP: con todo ya dentro y antes de firmar.
/usr/bin/python3 -I -B "$ROOT/scripts/manifiesto_paquete.py" generar "$APP" --version "$VERSION" || exit 1

# La firma va al final, con todo el contenido ya dentro (icono, IconosDock,
# Info.plist): cualquier cambio posterior la invalidaría. Frameworks, dylibs,
# ejecutables auxiliares y extensiones se firman antes que la app y con su misma
# identidad. Las firmas con certificado incrustan además un requisito designado
# explícito para que TCC reconozca la misma app entre compilaciones.
firma_bundle "$APP"
/usr/bin/python3 -I -B "$ROOT/scripts/manifiesto_paquete.py" verificar "$APP" || exit 1
codesign -d -r- "$APP"
# La identidad declarada tiene que ser la de la firma real: si no, la app no podría usar sus claves.
if ! codesign --verify --strict \
        -R="$(identidad_requisito_sellado "$BUNDLE_ID" "$IDENTIDAD_TIPO" "$IDENTIDAD_VALOR")" "$APP"; then
    echo "error: la firma de $APP no es la identidad que declara su Info.plist ($IDENTIDAD_TIPO)." >&2
    exit 1
fi

# Lo que TCC evaluará tiene que ser exactamente el requisito previsto: si el
# publicado no es el anclado al certificado, la próxima compilación volvería a
# pedir el permiso y el fallo debe verse aquí, no en el diálogo de macOS.
if [ "$FIRMA_CON_IDENTIDAD" -eq 1 ]; then
    REQUISITO_NUEVO="$(identidad_requisito "$APP")"
    if codesign -dv --verbose=2 "$APP" 2>&1 | grep -q 'Signature=adhoc'; then
        echo "error: $APP quedó firmada ad hoc; macOS volvería a pedir el volumen." >&2
        exit 1
    fi
    if [ "$REQUISITO_NUEVO" != "$REQUISITO_ESPERADO" ]; then
        echo "error: el requisito designado de $APP no es el previsto." >&2
        echo "       esperado: $REQUISITO_ESPERADO" >&2
        echo "       obtenido: ${REQUISITO_NUEVO:-ninguno}" >&2
        exit 1
    fi
fi

# Solo se sustituye la app de destino cuando el bundle temporal está completo,
# firmado y verificado. El renombrado del nuevo bundle ocurre dentro del mismo
# volumen; si falla, el trap restaura la app anterior desde su respaldo.
# La compilación tarda: el candado y la app parada se comprueban otra vez justo
# antes de cada movimiento que escribe en la app de la ranura.
# El almacén de X vive fuera del bundle (WKWebsiteDataStore con identificador propio, bajo
# ~/Library/WebKit): sustituir la app no borra sus cookies ni su sesión. Este script no toca
# ~/Library/WebKit; solo reemplaza el bundle y sus recursos.
if [ -e "$APP_FINAL" ] || [ -L "$APP_FINAL" ]; then
    # La app anterior se aparta a BRIDA_BUILDS, nunca a ~/Applications: si el proceso
    # muere a mitad, la copia queda fuera de la carpeta de la app.
    RESPALDO_DIR="$(/usr/bin/mktemp -d "$BRIDA_BUILDS/respaldo-empaquetar.XXXXXX")" || {
        echo "error: no se pudo preparar el respaldo de la app anterior en BRIDA_BUILDS" >&2
        exit 1
    }
    APP_REEMPLAZO_BACKUP="$RESPALDO_DIR/$(basename -- "$APP_FINAL")"
    if [ -n "$RANURA_DESTINO" ]; then
        ranura_guardia_empaquetado "$RANURA_DESTINO" "$APP_FINAL" || exit 3
    fi
    if ! mv "$APP_FINAL" "$APP_REEMPLAZO_BACKUP"; then
        echo "error: no se pudo apartar $APP_FINAL después de validar el nuevo bundle" >&2
        exit 1
    fi
fi
if [ -n "$RANURA_DESTINO" ]; then
    ranura_guardia_empaquetado "$RANURA_DESTINO" "$APP_FINAL" || exit 3
fi
if ! mv "$APP" "$APP_FINAL"; then
    if [ -n "$APP_REEMPLAZO_BACKUP" ] && { [ -e "$APP_REEMPLAZO_BACKUP" ] || [ -L "$APP_REEMPLAZO_BACKUP" ]; }; then
        if mv "$APP_REEMPLAZO_BACKUP" "$APP_FINAL"; then
            APP_REEMPLAZO_BACKUP=""
        fi
    fi
    echo "error: no se pudo promover el bundle validado a $APP_FINAL" >&2
    exit 1
fi
APP="$APP_FINAL"
APP_REEMPLAZO_BACKUP=""

echo "==> App lista: $APP"
echo "    bundle ID: $BUNDLE_ID (LSMinimumSystemVersion $LS_MIN)"
echo "    ranura: ${RANURA_ELEGIDA:-—} · candado: $(ranura_candado "${RANURA_ELEGIDA:-1}" 2>/dev/null || echo '—')"
echo "    versión: $VERSION (compilación $BUILD_NUMBER)"
echo "    icono: ${ICONO:-brida (por defecto)}"
if [ "$FIRMA_CON_IDENTIDAD" -eq 1 ]; then
    echo "    identidad: $IDENTIDAD_VISIBLE · hoja $HOJA_IDENTIDAD (requisito estable para TCC)"
fi
