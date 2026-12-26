#!/bin/bash
# Instala Brida conservando cada versión anterior y revirtiendo sola si la nueva
# no arranca o no supera su autocomprobación.
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)"
. "$ROOT/scripts/arquitectura.sh"
brida_exigir_apple_silicon || exit 2
BRIDA_PROJECT_ROOT="${BRIDA_PROJECT_ROOT:-$(CDPATH= cd -- "$ROOT/.." && pwd -P)}"
. "$ROOT/scripts/rutas-brida.sh"
mkdir -p "$BRIDA_TMP" || { echo "error: no se pudo preparar BRIDA_TMP=$BRIDA_TMP" >&2; exit 2; }
TMPDIR="${TMPDIR:-$BRIDA_TMP}"
export TMPDIR
if [ ! -f "$ROOT/scripts/identidad-firma.sh" ]; then
    echo "error: falta scripts/identidad-firma.sh; instalar.sh necesita" >&2
    echo "       ese módulo (define el requisito designado estable)." >&2
    exit 2
fi
. "$ROOT/scripts/identidad-firma.sh"
ORIGEN="${ORIGEN:-$BRIDA_BUILDS/Brida.app}"
DESTINO="${DESTINO:-$HOME/Applications/Brida.app}"
. "$ROOT/scripts/identificador.sh"
# El de la app instalada, si la hay: con otro, macOS la trata como una app distinta. Lo fija `fijar_identificador`.
BUNDLE_ESPERADO="$BRIDA_IDENTIFICADOR"
ARGUMENTO_AUTOCOMPROBACION="--autocomprobacion-instalacion"
TIEMPO_AUTOCOMPROBACION="${TIEMPO_AUTOCOMPROBACION:-20}"
ARGUMENTO_PRECOMPROBACION_LLVAVERO="--verificar-lectura-llavero-sin-ui"
TIEMPO_PRECOMPROBACION_LLVAVERO="${TIEMPO_PRECOMPROBACION_LLVAVERO:-120}"
case "$TIEMPO_PRECOMPROBACION_LLVAVERO" in
    ''|*[!0-9]*)
        echo "error: TIEMPO_PRECOMPROBACION_LLVAVERO debe ser un entero entre 1 y 600." >&2
        exit 2
        ;;
esac
if [ "$TIEMPO_PRECOMPROBACION_LLVAVERO" -lt 1 ] || [ "$TIEMPO_PRECOMPROBACION_LLVAVERO" -gt 600 ]; then
    echo "error: TIEMPO_PRECOMPROBACION_LLVAVERO debe ser un entero entre 1 y 600." >&2
    exit 2
fi
TIEMPO_LIMITE_PRECOMPROBACION_LLVAVERO=$((TIEMPO_PRECOMPROBACION_LLVAVERO + 5))
REVERTIR=0
TEMP_DIR=""
RESPALDO=""
INSTALACION_INICIADA=0
MODO=""
PAQUETE=""
HUELLA=""
PREPARACION=""
COPIA=""
ORIGEN_DADO=0

uso() {
    cat <<'USO'
Uso: scripts/instalar.sh [--origen Brida.app] [--destino Brida.app] [--revertir]
     scripts/instalar.sh --preparar <paquete.zip> --huella <sha256> [--preparacion <carpeta>]
     scripts/instalar.sh --promover <copia preparada.app> [--destino Brida.app]

--preparar es el staging de una actualización publicada: comprueba que la huella
sha256 del paquete coincide con la publicada, lo descomprime en una carpeta de
preparación y valida la copia (identificador, firma, autocomprobación y preflight
del llavero) sin tocar la app instalada. --promover instala esa copia preparada,
que tiene que ser más nueva que la instalada, con el mismo respaldo y la misma
reversión automática que una instalación normal.

Quién firma se comprueba antes de ejecutar nada: la copia tiene que estar firmada
con una identidad de Apple que declare un TeamIdentifier, y la firma real debe
satisfacer el requisito que construye el propio instalador con el equipo de la
app instalada. Una firma ad hoc, un certificado local sin equipo o un requisito
incrustado a mano no bastan. Si un rechazo ocurre, no queda nada descomprimido en
la carpeta de preparación.

Instala una copia ya empaquetada en ~/Applications/Brida.app. Antes de tocar el
destino, la copia nueva debe superar `--autocomprobacion-instalacion` y traer el
preflight de lectura del llavero. Después de instalarla, ya en su ruta definitiva,
se comprueba otra vez la autocomprobación y el acceso a la clave:
la ACL del llavero confía en la ruta instalada, no en la copia temporal. Si algo
falla, se restaura sola la versión anterior. Cada instalación conserva la app
anterior como Brida.app.respaldo-<fecha>.

--revertir restaura la copia de seguridad más reciente y guarda la versión
sustituida como Brida.app.revertida-<fecha>; la restaurada también pasa su
autocomprobación y la lectura del llavero desde su ruta instalada, y si falla se
vuelve a dejar la versión anterior.

La app debe estar cerrada: si Brida se está ejecutando desde el destino, el
guion se detiene sin tocar nada.

Variables: TIEMPO_AUTOCOMPROBACION (20 s), TIEMPO_PRECOMPROBACION_LLVAVERO (120 s, de 1 a 600), ORIGEN y DESTINO.
La primera vez se espera el identificador dev.swon.brida; BRIDA_IDENTIFICADOR indica otro.
Si ya hay una Brida instalada, el paquete tiene que llevar el suyo.
BRIDA_TEAM_ID fija el equipo con el que se comprueba un paquete publicado cuando no
hay app instalada; sin él se usa el de la identidad «Apple Development» del llavero.
Si macOS pide autorizar la clave, el proceso permanece activo mientras eliges la opción
de autorización permanente que muestre el sistema. Para instalaciones desatendidas,
reduce TIEMPO_PRECOMPROBACION_LLVAVERO para que el instalador falle y revierta antes.
PERMITIR_ROTACION_IDENTIDAD=1 autoriza cambiar la identidad de firma instalada;
sin él se rechaza porque TCC y el llavero dependen de esa identidad. La rotación no
exime de la firma: un paquete ad hoc se rechaza igual.
USO
}

error() {
    echo "error: $*" >&2
    exit 1
}

normalizar() {
    local ruta="$1"
    local padre nombre
    case "$ruta" in
        /*) ;;
        *) ruta="$PWD/$ruta" ;;
    esac
    padre="$(dirname -- "$ruta")"
    nombre="$(basename -- "$ruta")"
    [ -d "$padre" ] || error "no existe la carpeta contenedora: $padre"
    padre="$(CDPATH= cd -- "$padre" && pwd -P)"
    printf '%s/%s\n' "${padre%/}" "$nombre"
}

id_bundle() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null
}

fijar_identificador() {
    local instalado
    [ -f "$DESTINO/Contents/Info.plist" ] || return 0
    instalado="$(id_bundle "$DESTINO")" || error "no se pudo leer el identificador de la app instalada: $DESTINO"
    BUNDLE_ESPERADO="$instalado"
}

ejecutable_bundle() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist" 2>/dev/null
}

version_bundle() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null
}

compilacion_bundle() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$1/Contents/Info.plist" 2>/dev/null
}

requisito_designado() {
    identidad_requisito "$1"
}

# TeamIdentifier válido que declara la firma de una app; vacío si no declara
# equipo. codesign imprime literalmente «TeamIdentifier=not set» cuando la firma
# es ad hoc o de un certificado local: eso no es un equipo, es «ninguno».
equipo_de_firma() {
    local equipo
    equipo="$(/usr/bin/codesign -dv --verbose=2 "$1" 2>&1 |
        /usr/bin/sed -n 's/^TeamIdentifier=//p' | /usr/bin/head -1)"
    identidad_equipo_valido "$equipo" || return 0
    printf '%s\n' "$equipo"
}

# 0 si la app lleva alguna firma. Un bundle sin firmar hace que `codesign -dv`
# falle con un mensaje de codesign poco claro; esta comprobación da el motivo.
firma_presente() {
    /usr/bin/codesign -dv "$1" >/dev/null 2>&1
}

# 0 si la firma es ad hoc. Una firma ad hoc no la emite nadie: cualquiera puede
# producirla, así que no identifica al publicador ni satisface un requisito que
# ancle en un certificado.
firma_adhoc() {
    /usr/bin/codesign -dv --verbose=2 "$1" 2>&1 | /usr/bin/grep -qx 'Signature=adhoc'
}

# Equipo de la primera identidad «Apple Development» del llavero de inicio de
# sesión: mientras no haya Developer ID, es la identidad con la que se firman las
# compilaciones. Solo lee certificados; no firma ni abre ningún diálogo.
equipo_de_desarrollo() {
    local equipo
    equipo="$(/usr/bin/security find-certificate -a -c "Apple Development" -p \
            "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null |
        /usr/bin/openssl crl2pkcs7 -nocrl -certfile /dev/stdin 2>/dev/null |
        /usr/bin/openssl pkcs7 -print_certs -noout 2>/dev/null |
        /usr/bin/sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | /usr/bin/head -1)"
    identidad_equipo_valido "$equipo" || return 0
    printf '%s\n' "$equipo"
}

# Equipo con el que Brida exige que esté firmado un paquete publicado. Sale de la
# firma de la app instalada, nunca de un literal: si mañana se pasa a Developer ID
# con otro equipo, la puerta sigue sola. Sin app instalada se usa BRIDA_TEAM_ID y,
# si no está, la identidad de desarrollo disponible.
equipo_esperado() {
    local equipo=""
    if [ -f "$DESTINO/Contents/Info.plist" ]; then
        equipo="$(equipo_de_firma "$DESTINO")"
    fi
    if [ -z "$equipo" ] && identidad_equipo_valido "${BRIDA_TEAM_ID:-}"; then
        equipo="$BRIDA_TEAM_ID"
    fi
    if [ -z "$equipo" ]; then
        equipo="$(equipo_de_desarrollo)"
    fi
    printf '%s\n' "$equipo"
}

# El paquete descargado no se ejecuta antes de comprobar quién lo firma.
# `codesign --verify --deep --strict` solo detecta una firma corrupta: acepta sin
# error una firma ad hoc, y el requisito que el propio paquete incrusta es texto
# que el atacante elige. Por eso, antes de la autocomprobación (que ejecuta el
# binario), se exige una identidad de firma emitida por Apple con equipo, se
# compara con la de la app instalada y se comprueba **criptográficamente** que el
# candidato satisface un requisito que construye Brida, nunca el del candidato.
exigir_identidad_candidato() {
    local app="$1"
    local requisito requisito_instalado equipo_candidato equipo_instalado esperado
    local compatible=1 rotacion=0 requerido
    if firma_adhoc "$app"; then
        error "la copia preparada está firmada ad hoc: no se ejecutó nada.
  copia: $app
Una firma ad hoc no la emite ninguna autoridad: cualquiera puede producirla, así
que no acredita quién publicó el paquete. Fírmalo con la identidad de Brida
(empaquetar.sh FIRMA=equipo o FIRMA=estable)."
    fi
    requisito="$(requisito_designado "$app")"
    [ -n "$requisito" ] \
        || error "la copia preparada no tiene un requisito designado legible: $app"
    if ! identidad_estable "$requisito"; then
        error "la copia preparada no tiene una identidad de firma estable: no se ejecutó nada.
  requisito: $requisito
Un paquete descargado sin identidad de firma verificable (ad hoc o sin firma)
podría ser de cualquiera. Fírmalo con la identidad estable (FIRMA=estable)."
    fi
    equipo_candidato="$(equipo_de_firma "$app")"
    if [ -z "$equipo_candidato" ]; then
        error "la copia preparada no declara TeamIdentifier: no se ejecutó nada.
  copia: $app
Una firma sin equipo (ad hoc o con un certificado local) no se puede comparar con
la de la app instalada ni acredita un publicador. Fírmala con la identidad de
Brida (empaquetar.sh FIRMA=equipo o FIRMA=estable)."
    fi
    esperado="$(equipo_esperado)"
    if [ -z "$esperado" ]; then
        error "no se pudo determinar el equipo de firma esperado: no se ejecutó nada.
  copia: $app
No hay una app instalada con TeamIdentifier, ni BRIDA_TEAM_ID, ni una identidad
«Apple Development» en el llavero de inicio de sesión. Sin un equipo conocido no
se puede acreditar quién publicó el paquete: instala Brida desde una copia local
firmada por su equipo o define BRIDA_TEAM_ID."
    fi
    if [ -f "$DESTINO/Contents/Info.plist" ]; then
        requisito_instalado="$(requisito_designado "$DESTINO")"
        equipo_instalado="$(equipo_de_firma "$DESTINO")"
        identidad_compatible "$requisito_instalado" "$requisito" || compatible=0
        if [ -n "$equipo_instalado" ] && [ "$equipo_candidato" != "$equipo_instalado" ]; then
            compatible=0
        fi
        if [ "$compatible" -eq 0 ]; then
            if [ "${PERMITIR_ROTACION_IDENTIDAD:-0}" = "1" ]; then
                rotacion=1
                echo "AVISO: la copia preparada cambia la identidad de firma; macOS volverá a pedir" >&2
                echo "       los permisos de $DESTINO una vez." >&2
                echo "       antes: ${requisito_instalado:-ninguna} (equipo ${equipo_instalado:-ninguno})" >&2
                echo "       ahora: $requisito (equipo $equipo_candidato)" >&2
            else
                error "la copia preparada no conserva la identidad de firma de la app instalada: no se ejecutó nada.
  antes: ${requisito_instalado:-ninguna} (equipo ${equipo_instalado:-ninguno})
  ahora: $requisito (equipo $equipo_candidato)
TCC y el llavero anclan los permisos a esa identidad. Compila el paquete con la
identidad estable (FIRMA=estable) o repite con PERMITIR_ROTACION_IDENTIDAD=1 solo
si la rotación es deliberada."
            fi
        fi
    fi
    # El requisito lo construye Brida con el identificador del producto y el
    # equipo, nunca el que el candidato incruste. Con rotación autorizada el
    # equipo que se exige es el que el propio candidato declara (la rotación es
    # justo un cambio de equipo); sin rotación, el de la app instalada o el de
    # desarrollo. `-R` evalúa la firma real del paquete contra él: un requisito
    # designado forjado no sirve de nada aquí.
    if [ "$rotacion" -eq 1 ]; then
        esperado="$equipo_candidato"
    fi
    requerido="anchor apple generic and identifier \"$BUNDLE_ESPERADO\" and certificate leaf[subject.OU] = \"$esperado\""
    /usr/bin/codesign --verify --deep --strict -R "=$requerido" "$app" \
        || error "la firma real de la copia preparada no satisface el requisito de Brida: no se ejecutó nada.
  requisito: $requerido
  copia: $app
El paquete no está firmado por el equipo esperado (${esperado:-ninguno}). Puede
estar firmado con un certificado local, ad hoc o de otro equipo."
    # Con la app instalada firmada por un equipo y la identidad conservada, se
    # comprueba además que el candidato satisface el requisito designado de esa
    # app: es la comprobación criptográfica equivalente a la que hará TCC.
    if [ -n "$requisito_instalado" ] && [ -n "$equipo_instalado" ] && [ "$compatible" -eq 1 ]; then
        /usr/bin/codesign --verify --deep --strict -R "=$requisito_instalado" "$app" \
            || error "la firma real de la copia preparada no satisface el requisito de la app instalada: no se ejecutó nada.
  requisito instalado: $requisito_instalado
  copia: $app"
    fi
}

validar_bundle() {
    local app="$1"
    local id ejecutable
    [ -d "$app" ] && [ ! -L "$app" ] || error "la app no es una carpeta válida: $app"
    [ -f "$app/Contents/Info.plist" ] || error "falta Contents/Info.plist en $app"
    id="$(id_bundle "$app")" || error "no se pudo leer el identificador de $app"
    [ "$id" = "$BUNDLE_ESPERADO" ] || error "se esperaba el bundle $BUNDLE_ESPERADO, no $id.
Con otro identificador macOS trataría a Brida como una app distinta: perdería sus
permisos y sus preferencias. Empaquétala con BUNDLE_ID=$BUNDLE_ESPERADO."
    ejecutable="$(ejecutable_bundle "$app")" || error "no se pudo leer el ejecutable de $app"
    [ -n "$ejecutable" ] || error "el bundle no declara CFBundleExecutable: $app"
    [ -x "$app/Contents/MacOS/$ejecutable" ] \
        || error "el ejecutable no existe o no se puede ejecutar: $app/Contents/MacOS/$ejecutable"
    [ -n "$(version_bundle "$app")" ] || error "el bundle no declara CFBundleShortVersionString: $app"
    [ -n "$(compilacion_bundle "$app")" ] || error "el bundle no declara CFBundleVersion: $app"
}

marca_tiempo() {
    date -u '+%Y%m%dT%H%M%SZ'
}

ruta_unica() {
    local base="$1"
    local resultado="$base"
    local indice=2
    while [ -e "$resultado" ] || [ -L "$resultado" ]; do
        resultado="$base-$indice"
        indice=$((indice + 1))
    done
    printf '%s\n' "$resultado"
}

huella_normalizada() {
    local texto
    texto="$(printf '%s' "$1" | /usr/bin/tr '[:upper:]' '[:lower:]')"
    printf '%s' "${texto#sha256:}"
}

huella_valida() {
    case "$1" in
        *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 64 ]
}

# 0 si la versión $1 es posterior a $2. Compara componente a componente; un
# sufijo («1.3.0-beta») no cuenta como versión posterior.
version_mayor() {
    /usr/bin/awk -v a="$1" -v b="$2" 'BEGIN {
        na = split(a, pa, /[.-]/); nb = split(b, pb, /[.-]/)
        n = (na > nb) ? na : nb
        for (i = 1; i <= n; i++) {
            x = (i <= na) ? pa[i] : "0"
            y = (i <= nb) ? pb[i] : "0"
            if (x !~ /^[0-9]+$/) x = "0"
            if (y !~ /^[0-9]+$/) y = "0"
            if (x + 0 > y + 0) exit 0
            if (x + 0 < y + 0) exit 1
        }
        exit 1
    }'
}

# La aplicación de un paquete descomprimido: en la raíz o un nivel dentro.
app_de_la_carpeta() {
    local carpeta="$1" entrada interna
    for entrada in "$carpeta"/*.app; do
        [ -d "$entrada" ] && [ ! -L "$entrada" ] || continue
        printf '%s\n' "$entrada"
        return 0
    done
    for entrada in "$carpeta"/*; do
        [ -d "$entrada" ] && [ ! -L "$entrada" ] || continue
        for interna in "$entrada"/*.app; do
            [ -d "$interna" ] && [ ! -L "$interna" ] || continue
            printf '%s\n' "$interna"
            return 0
        done
    done
    return 1
}

# Borra un árbol aunque el paquete haya traído subcarpetas sin permiso de
# escritura (un zip puede conservar modos de solo lectura y `rm -rf` no las
# vaciaría). Nunca sigue enlaces simbólicos: `rm -rf` borra el enlace, no su
# destino, y el `find` de abajo solo recorre dentro del árbol.
quitar_arbol() {
    local arbol="$1"
    [ -n "$arbol" ] || return 0
    [ -e "$arbol" ] || [ -L "$arbol" ] || return 0
    /usr/bin/find "$arbol" -type d -exec /bin/chmod u+rwx {} + 2>/dev/null || true
    /bin/rm -rf "$arbol" 2>/dev/null || true
    [ ! -e "$arbol" ] && [ ! -L "$arbol" ]
}

# Staging de una actualización publicada: verifica la huella sha256, descomprime
# el paquete en una carpeta de preparación y valida la copia. No toca la app
# instalada. Si cualquier comprobación rechaza la copia, no queda nada en disco:
# el `.app` descomprimido se borra antes de salir.
#
# La carpeta se crea con `mktemp -d` (0700 y nombre atómico) sobre un directorio
# de trabajo privado, y solo se renombra a su nombre definitivo cuando todas las
# comprobaciones han pasado. Así un rechazo nunca deja una copia con su nombre
# final, y nadie puede adelantarse entre el `mkdir` y el `ditto`.
preparar() {
    local paquete huella calculada trabajo app final
    [ -f "$PAQUETE" ] || error "el paquete no existe: $PAQUETE"
    paquete="$(normalizar "$PAQUETE")"
    huella="$(huella_normalizada "$HUELLA")"
    huella_valida "$huella" \
        || error "--huella tiene que ser una huella sha256 de 64 caracteres hexadecimales"
    calculada="$(/usr/bin/shasum -a 256 "$paquete" | /usr/bin/awk '{print $1}')"
    [ "$calculada" = "$huella" ] \
        || error "la huella del paquete no coincide con la publicada (calculada $calculada)"
    PREPARACION="${PREPARACION:-$BRIDA_TMP/actualizacion}"
    /bin/mkdir -p "$PREPARACION" \
        || error "no se pudo preparar la carpeta de preparación: $PREPARACION"
    PREPARACION="$(normalizar "$PREPARACION")"
    trabajo="$(/usr/bin/mktemp -d "$PREPARACION/.preparando.XXXXXX")" \
        || error "no se pudo crear la carpeta de trabajo de la preparación: $PREPARACION"
    # Desde aquí, cualquier salida (error, Ctrl-C, TERM) borra el trabajo. El trap
    # de `salir` ya existe, pero se registra después de `preparar`; este cubre la
    # ventana en la que el paquete ya está descomprimido y aún no es de confianza.
    trap 'quitar_arbol "$trabajo" || true' EXIT INT TERM HUP
    /usr/bin/ditto -x -k "$paquete" "$trabajo" || error "no se pudo descomprimir el paquete"
    app="$(app_de_la_carpeta "$trabajo")" || error "el paquete no contiene ninguna aplicación"
    validar_bundle "$app"
    # Un paquete sin firma no tiene nada que verificar: el error genérico de
    # codesign («code has no resources…») no dice que el problema sea ese.
    firma_presente "$app" \
        || error "la copia preparada no está firmada: no se ejecutó nada.
  copia: $app
Un paquete publicado tiene que ir firmado con la identidad de Brida
(empaquetar.sh FIRMA=equipo o FIRMA=estable)."
    /usr/bin/codesign --verify --deep --strict "$app" \
        || error "la firma de la copia preparada no es válida: $app"
    # Quién firma se comprueba antes de ejecutar nada de la copia. La
    # autocomprobación de abajo ejecuta su binario; un paquete con firma ad hoc,
    # sin equipo o con otro equipo no llega a correr.
    exigir_identidad_candidato "$app"
    autocomprobar "$app" \
        || error "la copia preparada no supera su autocomprobación; no se tocó la app instalada"
    exigir_preflight_llavero "$app" \
        || error "la copia preparada no incorpora el preflight del llavero"
    if [ -f "$DESTINO/Contents/Info.plist" ]; then
        version_mayor "$(version_bundle "$app")" "$(version_bundle "$DESTINO")" \
            || error "la copia preparada ($(version_bundle "$app")) no es más nueva que la instalada ($(version_bundle "$DESTINO"))"
    fi
    # Todas las comprobaciones han pasado: la copia se publica con su nombre final.
    final="$(ruta_unica "$PREPARACION/preparada-$(marca_tiempo)")"
    /bin/mv "$trabajo" "$final" || error "no se pudo publicar la copia preparada en $final"
    trabajo=""
    trap - EXIT INT TERM HUP
    app="$(app_de_la_carpeta "$final")" || error "la copia preparada se perdió al publicarla: $final"
    echo "Copia preparada y verificada: $app"
    echo "Huella comprobada: $calculada"
    echo "Para instalarla: scripts/instalar.sh --promover \"$app\" --destino \"$DESTINO\""
}

# PID de la Brida del destino (ejecutable exacto). Solo detecta: nunca cierra
# nada. Sin destino no busca: un prefijo vacío casaría con todos los procesos.
proceso_en_marcha() {
    [ -n "${1:-}" ] || return 1
    /bin/ps -axwwo pid=,command= | /usr/bin/awk -v e="$1/Contents/MacOS/Brida" '
        { pid = $1; sub(/^[ \t]*[0-9]+[ \t]+/, "")
          if (index($0, e) == 1 && (length($0) == length(e) || substr($0, length(e) + 1, 1) == " ")) { print pid; exit } }'
}

# Una versión anterior no conoce el argumento de autocomprobación. No se puede
# exigir: la vuelta atrás debe poder restaurarla.
soporta_autocomprobacion() {
    /usr/bin/grep -a -q -- "$ARGUMENTO_AUTOCOMPROBACION" "$1" 2>/dev/null
}

soporta_precomprobacion_llavero() {
    /usr/bin/grep -a -q -- "$ARGUMENTO_PRECOMPROBACION_LLVAVERO" "$1" 2>/dev/null
}

# Comprueba la app ya colocada (o preparada) sin abrir ventana. Un cuelgue se
# corta con timeout; cualquier código distinto de 0 se considera fallo.
autocomprobar() {
    local app="$1"
    local ejecutable salida codigo=0
    ejecutable="$(ejecutable_bundle "$app")" || error "no se pudo leer el ejecutable de $app"
    if ! soporta_autocomprobacion "$app/Contents/MacOS/$ejecutable"; then
        echo "AVISO: $app es anterior a la autocomprobación; se omite esa comprobación." >&2
        return 0
    fi
    salida="$(/usr/bin/mktemp "$TMPDIR/brida-autocomprobacion.XXXXXX")"
    # La autocomprobación se ejecuta siempre con el almacén aislado activado,
    # aunque el binario sea el de la app instalada: nunca debe abrir el llavero.
    #
    # La firma no impide que DYLD_* u otras variables alteren bibliotecas,
    # intérpretes o la resolución de comandos de un candidato aún no confiable.
    # `-i` parte de un entorno vacío y solo conserva los valores que necesita la
    # autocomprobación; así también se excluyen variantes futuras de DYLD_*.
    /usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
        TMPDIR="$TMPDIR" LANG=C BRIDA_ALMACEN_AISLADO=1 \
        /usr/bin/timeout "$TIEMPO_AUTOCOMPROBACION" \
        "$app/Contents/MacOS/$ejecutable" "$ARGUMENTO_AUTOCOMPROBACION" >"$salida" 2>&1 \
        || codigo=$?
    if [ "$codigo" -ne 0 ]; then
        echo "error: la app no superó su autocomprobación (código $codigo)" >&2
        /usr/bin/sed -n '1,20p' "$salida" >&2
        /bin/rm -f "$salida"
        return 1
    fi
    /bin/rm -f "$salida"
    return 0
}

# Comprobación estática: solo lee el binario (no lo ejecuta) y rechaza una app
# anterior al preflight antes de mover nada.
exigir_preflight_llavero() {
    local app="$1"
    local ejecutable
    ejecutable="$(ejecutable_bundle "$app")" || return 1
    if ! soporta_precomprobacion_llavero "$app/Contents/MacOS/$ejecutable"; then
        echo "error: el ejecutable no incorpora el preflight del llavero: $app" >&2
        return 1
    fi
    return 0
}

# Lee la clave desde la app YA INSTALADA ($DESTINO), nunca desde la copia
# temporal: la ACL del llavero confía en la ruta instalada. La consulta puede
# mostrar el diálogo de SecurityAgent y espera hasta el límite configurable.
precomprobar_lectura_llavero() {
    local app="$1"
    local ejecutable salida codigo=0 ruta
    ejecutable="$(ejecutable_bundle "$app")" || error "no se pudo leer el ejecutable de $app"
    ruta="$app/Contents/MacOS/$ejecutable"
    salida="$(/usr/bin/mktemp "$TMPDIR/brida-llavero-preflight.XXXXXX")"
    echo "Verificando el acceso al llavero; si macOS pide autorización, el instalador esperará hasta $TIEMPO_PRECOMPROBACION_LLVAVERO s para que la concedas."
    /usr/bin/env -u BRIDA_ALMACEN_AISLADO \
        BRIDA_VERIFICAR_LLVAVERO_PREINSTALACION=1 \
        BRIDA_PRECOMPROBACION_LLVAVERO_CON_UI=1 \
        BRIDA_TIEMPO_PRECOMPROBACION_LLVAVERO="$TIEMPO_PRECOMPROBACION_LLVAVERO" \
        BRIDA_VERIFICAR_LLVAVERO_EJECUTABLE="$ruta" \
        /usr/bin/timeout "$TIEMPO_LIMITE_PRECOMPROBACION_LLVAVERO" \
        "$ruta" "$ARGUMENTO_PRECOMPROBACION_LLVAVERO" >"$salida" 2>&1 || codigo=$?
    if [ "$codigo" -ne 0 ] || ! /usr/bin/grep -Eq '^Lectura del llavero: OK( \(sin clave previa\))?$' "$salida"; then
        echo "error: la app instalada no obtuvo acceso a la clave de confirmación (código $codigo)" >&2
        /usr/bin/sed 's/^/  | /' "$salida" >&2
        /bin/rm -f "$salida"
        return 1
    fi
    /bin/rm -f "$salida"
    echo "Acceso al llavero verificado desde $app."
    return 0
}

# El requisito designado debe ser el mismo: si cambia, TCC y el llavero vuelven
# a pedir permiso en cada compilación. Solo se avisa si el sistema no lo expone.
mismo_requisito() {
    local origen="$1" destino="$2"
    local r_origen r_destino
    r_origen="$(requisito_designado "$origen")"
    r_destino="$(requisito_designado "$destino")"
    if [ -z "$r_origen" ] || [ -z "$r_destino" ]; then
        echo "AVISO: no se pudo comparar el requisito designado de las dos apps." >&2
        return 0
    fi
    if [ "$r_origen" != "$r_destino" ]; then
        echo "error: el requisito designado cambió; TCC y el llavero volverían a pedir permiso" >&2
        echo "  origen:  $r_origen" >&2
        echo "  destino: $r_destino" >&2
        return 1
    fi
    return 0
}

# En una instalación fallida la app nueva se aparta (nunca se borra) y se
# devuelve el respaldo. Si no había versión anterior, el destino queda libre.
restaurar_si_hace_falta() {
    local fallo
    if [ "$INSTALACION_INICIADA" -eq 1 ] && { [ -e "$DESTINO" ] || [ -L "$DESTINO" ]; }; then
        fallo="$(ruta_unica "$DESTINO.fallida-$(marca_tiempo)")"
        if ! /bin/mv "$DESTINO" "$fallo"; then
            echo "error: no se pudo apartar la app fallida; el respaldo sigue en ${RESPALDO:-ninguno}" >&2
            return 1
        fi
        echo "Instalación fallida apartada en $fallo" >&2
    fi
    if [ -z "$RESPALDO" ] || [ ! -d "$RESPALDO" ]; then
        return 0
    fi
    if ! /bin/mv "$RESPALDO" "$DESTINO"; then
        echo "error: no se pudo restaurar el respaldo; sigue conservado en $RESPALDO" >&2
        return 1
    fi
    RESPALDO=""
    echo "Se restauró la versión anterior en $DESTINO" >&2
}

salir() {
    local codigo=$?
    trap - EXIT
    if [ "$codigo" -ne 0 ]; then
        restaurar_si_hace_falta || true
    fi
    if [ -n "$TEMP_DIR" ] && [ -d "$TEMP_DIR" ]; then
        /bin/rm -rf "$TEMP_DIR"
    fi
    exit "$codigo"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --origen)
            [ "$#" -ge 2 ] || error "--origen necesita una ruta"
            ORIGEN="$2"
            ORIGEN_DADO=1
            shift 2
            ;;
        --destino)
            [ "$#" -ge 2 ] || error "--destino necesita una ruta"
            DESTINO="$2"
            shift 2
            ;;
        --revertir)
            REVERTIR=1
            shift
            ;;
        --preparar)
            [ "$#" -ge 2 ] || error "--preparar necesita el paquete"
            MODO="preparar"
            PAQUETE="$2"
            shift 2
            ;;
        --promover)
            [ "$#" -ge 2 ] || error "--promover necesita la copia preparada"
            MODO="promover"
            COPIA="$2"
            shift 2
            ;;
        --huella)
            [ "$#" -ge 2 ] || error "--huella necesita la huella sha256 publicada"
            HUELLA="$2"
            shift 2
            ;;
        --preparacion)
            [ "$#" -ge 2 ] || error "--preparacion necesita una carpeta"
            PREPARACION="$2"
            shift 2
            ;;
        -h|--ayuda)
            uso
            exit 0
            ;;
        *)
            error "opción desconocida: $1"
            ;;
    esac
done

# El destino se valida antes de elegir el modo: `--preparar` compara la identidad
# con la app instalada, y una variable DESTINO del entorno no puede hacerle mirar
# una ruta arbitraria (o inexistente) para saltarse esa comparación. Un destino
# simbólico o mal formado se rechaza igual en los tres modos.
#
# Antes del despacho solo se hace absoluto y se comprueba su forma: una primera
# instalación puede tener el destino en una carpeta que aún no existe, y
# `normalizar` exige que la carpeta contenedora exista. Los modos que escriben
# vuelven a normalizarlo, ya en modo estricto, más abajo.
case "$DESTINO" in
    /*) ;;
    *) DESTINO="$PWD/$DESTINO" ;;
esac
case "$DESTINO" in
    *.app) ;;
    *) error "el destino debe terminar en .app" ;;
esac
[ "$DESTINO" != "/" ] || error "el destino no puede ser la raíz del sistema"
[ ! -L "$DESTINO" ] || error "el destino no puede ser un enlace simbólico"
if [ -d "$(dirname -- "$DESTINO")" ]; then
    DESTINO="$(normalizar "$DESTINO")"
fi

fijar_identificador

case "$MODO" in
    preparar)
        [ "$REVERTIR" -eq 0 ] || error "--preparar y --revertir no se pueden combinar"
        [ -z "$COPIA" ] || error "--preparar y --promover no se pueden combinar"
        [ -n "$HUELLA" ] || error "--preparar necesita --huella con la huella sha256 publicada"
        preparar
        exit 0
        ;;
    promover)
        [ "$REVERTIR" -eq 0 ] || error "--promover y --revertir no se pueden combinar"
        [ "$ORIGEN_DADO" -eq 0 ] || error "--promover y --origen no se pueden combinar"
        [ -z "$HUELLA" ] || error "--huella solo se usa con --preparar"
        [ -z "$PREPARACION" ] || error "--preparacion solo se usa con --preparar"
        ORIGEN="$COPIA"
        ;;
    "")
        [ -z "$HUELLA" ] || error "--huella solo se usa con --preparar"
        [ -z "$PREPARACION" ] || error "--preparacion solo se usa con --preparar"
        ;;
esac

DESTINO="$(normalizar "$DESTINO")"

if pid="$(proceso_en_marcha "$DESTINO")" && [ -n "$pid" ]; then
    error "Brida está abierta desde $DESTINO (PID $pid); ciérrala antes de instalar o revertir"
fi

trap salir EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$REVERTIR" -eq 1 ]; then
    RESPALDO_MAS_RECIENTE=""
    RESPALDO_PREPARADO=""
    for candidato in "$DESTINO".respaldo-*; do
        [ -d "$candidato" ] && [ ! -L "$candidato" ] || continue
        [ -f "$candidato/Contents/Info.plist" ] || continue
        id="$(id_bundle "$candidato" || true)"
        [ "$id" = "$BUNDLE_ESPERADO" ] || continue
        if [ -z "$RESPALDO_MAS_RECIENTE" ] || [[ "$candidato" > "$RESPALDO_MAS_RECIENTE" ]]; then
            RESPALDO_MAS_RECIENTE="$candidato"
        fi
    done
    [ -n "$RESPALDO_MAS_RECIENTE" ] || error "no hay un respaldo Brida que se pueda restaurar junto a $DESTINO"
    validar_bundle "$RESPALDO_MAS_RECIENTE"
    # «symlinks»: el respaldo es una app que se usó y puede llevar el icono que eligió la persona, un dato del Finder
    # que «--strict» a secas rechaza. El sello y los enlaces se comprueban igual.
    /usr/bin/codesign --verify --deep --strict=symlinks "$RESPALDO_MAS_RECIENTE" \
        || error "la firma del respaldo no es válida: $RESPALDO_MAS_RECIENTE"
    REQUISITO_RESPALDO="$(requisito_designado "$RESPALDO_MAS_RECIENTE")"
    REQUISITO_DESTINO=""
    if [ -e "$DESTINO" ]; then
        REQUISITO_DESTINO="$(requisito_designado "$DESTINO")"
    fi
    if ! identidad_compatible "$REQUISITO_DESTINO" "$REQUISITO_RESPALDO" \
            && [ "${PERMITIR_ROTACION_IDENTIDAD:-0}" != "1" ]; then
        error "la vuelta atrás cambiaría la identidad de firma; no se sustituyó nada"
    fi
    TEMP_DIR="$(/usr/bin/mktemp -d "$(dirname -- "$DESTINO")/.brida-instalar.XXXXXX")"
    RESPALDO_PREPARADO="$TEMP_DIR/Brida.app"
    /usr/bin/ditto "$RESPALDO_MAS_RECIENTE" "$RESPALDO_PREPARADO" \
        || error "no se pudo preparar el respaldo para validarlo"
    /usr/bin/codesign --verify --deep --strict=symlinks "$RESPALDO_PREPARADO" \
        || error "la copia preparada del respaldo no conserva una firma válida"
    autocomprobar "$RESPALDO_PREPARADO" \
        || error "el respaldo no supera su autocomprobación; no se restauró nada"
    exigir_preflight_llavero "$RESPALDO_PREPARADO" \
        || error "el respaldo no incorpora el preflight del llavero; no se sustituyó la app actual"
    actual=""
    if [ -e "$DESTINO" ]; then
        validar_bundle "$DESTINO"
        actual="$(ruta_unica "$DESTINO.revertida-$(marca_tiempo)")"
        /bin/mv "$DESTINO" "$actual" || error "no se pudo conservar la versión actual en $actual"
    fi
    if /bin/mv "$RESPALDO_MAS_RECIENTE" "$DESTINO"; then
        RESPALDO=""
    else
        [ -z "$actual" ] || /bin/mv "$actual" "$DESTINO" || true
        error "no se pudo restaurar $RESPALDO_MAS_RECIENTE"
    fi
    if ! /usr/bin/codesign --verify --deep --strict=symlinks "$DESTINO"; then
        fallo="$(ruta_unica "$DESTINO.fallida-$(marca_tiempo)")"
        /bin/mv "$DESTINO" "$fallo" || true
        [ -z "$actual" ] || /bin/mv "$actual" "$DESTINO" || true
        error "la firma no supera la verificación tras restaurar; se mantiene la versión anterior"
    fi
    if ! autocomprobar "$DESTINO"; then
        fallo="$(ruta_unica "$DESTINO.fallida-$(marca_tiempo)")"
        /bin/mv "$DESTINO" "$fallo" || true
        [ -z "$actual" ] || /bin/mv "$actual" "$DESTINO" || true
        error "la versión restaurada no supera su autocomprobación; se mantiene la versión anterior"
    fi
    if ! precomprobar_lectura_llavero "$DESTINO"; then
        fallo="$(ruta_unica "$DESTINO.fallida-$(marca_tiempo)")"
        /bin/mv "$DESTINO" "$fallo" || true
        [ -z "$actual" ] || /bin/mv "$actual" "$DESTINO" || true
        error "la versión restaurada no obtuvo acceso a la clave; se mantiene la versión anterior"
    fi
    /bin/rm -rf "$TEMP_DIR"
    TEMP_DIR=""
    echo "Vuelta atrás completada: $DESTINO"
    echo "Versión instalada: $(version_bundle "$DESTINO") (compilación $(compilacion_bundle "$DESTINO"))"
    [ -z "$actual" ] || echo "La versión sustituida se conservó en $actual"
    trap - EXIT INT TERM
    exit 0
fi

ORIGEN="$(normalizar "$ORIGEN")"
case "$ORIGEN" in
    *.app) ;;
    *) error "el origen debe terminar en .app" ;;
esac
[ "$ORIGEN" != "$DESTINO" ] || error "origen y destino no pueden ser la misma app"
validar_bundle "$ORIGEN"
/usr/bin/codesign --verify --deep --strict "$ORIGEN" \
    || error "la firma del origen no es válida: $ORIGEN"
if [ "$MODO" = promover ] && [ -f "$DESTINO/Contents/Info.plist" ]; then
    version_mayor "$(version_bundle "$ORIGEN")" "$(version_bundle "$DESTINO")" \
        || error "la copia preparada ($(version_bundle "$ORIGEN")) no es más nueva que la instalada ($(version_bundle "$DESTINO")); no se tocó nada"
fi

if [ -e "$DESTINO" ]; then
    validar_bundle "$DESTINO"
fi

REQUISITO_ORIGEN="$(requisito_designado "$ORIGEN")"
REQUISITO_DESTINO=""
if [ -e "$DESTINO" ]; then
    REQUISITO_DESTINO="$(requisito_designado "$DESTINO")"
fi

# TCC ancla los permisos de la app instalada (el acceso al volumen extraíble
# entre ellos) a su requisito designado. Instalar una app con otra identidad
# —o con firma ad hoc, que no tiene identidad estable— los pierde y macOS
# vuelve a pedir cada permiso. Se detiene antes de tocar el destino.
if ! identidad_compatible "$REQUISITO_DESTINO" "$REQUISITO_ORIGEN"; then
    if [ "${PERMITIR_ROTACION_IDENTIDAD:-0}" = "1" ]; then
        echo "AVISO: la identidad de firma cambia; macOS volverá a pedir los permisos" >&2
        echo "       de $DESTINO una vez." >&2
        echo "       antes: ${REQUISITO_DESTINO:-ninguna}" >&2
        echo "       ahora: ${REQUISITO_ORIGEN:-ninguna}" >&2
    else
        error "$(identidad_errores_compatibilidad "$REQUISITO_DESTINO" "$REQUISITO_ORIGEN")
Compila el origen con la identidad estable (FIRMA=estable) o repite con
PERMITIR_ROTACION_IDENTIDAD=1 solo si la rotación es deliberada."
    fi
fi

PADRE="$(dirname -- "$DESTINO")"
TEMP_DIR="$(/usr/bin/mktemp -d "$PADRE/.brida-instalar.XXXXXX")"
NUEVA="$TEMP_DIR/Brida.app"
/usr/bin/ditto "$ORIGEN" "$NUEVA" || error "no se pudo preparar la app nueva"
/usr/bin/codesign --verify --deep --strict "$NUEVA" \
    || error "la copia preparada no conserva una firma válida"
autocomprobar "$NUEVA" \
    || error "la copia preparada no supera su autocomprobación; no se tocó la versión instalada"
exigir_preflight_llavero "$NUEVA" \
    || error "la copia preparada no incorpora el preflight del llavero; no se tocó la versión instalada"
# ~/.local/bin enlaza aquí: una edición a través del enlace rompe el sello de la app y deja al backend sin firma.
/usr/bin/find "$NUEVA/Contents/Resources/backend/bin" -type f -exec /bin/chmod a-w {} + \
    || error "no se pudieron proteger las órdenes de la app"
mismo_requisito "$ORIGEN" "$NUEVA" \
    || error "la copia preparada cambió el requisito designado"
[ "$(version_bundle "$NUEVA")" = "$(version_bundle "$ORIGEN")" ] \
    || error "la copia preparada cambió la versión"
[ "$(compilacion_bundle "$NUEVA")" = "$(compilacion_bundle "$ORIGEN")" ] \
    || error "la copia preparada cambió la compilación"

if [ -e "$DESTINO" ]; then
    respaldo_candidato="$(ruta_unica "$DESTINO.respaldo-$(marca_tiempo)")"
    /bin/mv "$DESTINO" "$respaldo_candidato" || error "no se pudo respaldar la versión actual"
    RESPALDO="$respaldo_candidato"
fi
INSTALACION_INICIADA=1
/bin/mv "$NUEVA" "$DESTINO" || error "no se pudo colocar la app nueva"
mismo_requisito "$ORIGEN" "$DESTINO" \
    || error "el requisito designado cambió al instalar"
/usr/bin/codesign --verify --deep --strict "$DESTINO" \
    || error "la firma no superó la verificación después de instalar"
autocomprobar "$DESTINO" \
    || error "la app instalada no arranca o falla su autocomprobación"
[ "$(version_bundle "$DESTINO")" = "$(version_bundle "$ORIGEN")" ] \
    || error "la versión instalada no coincide con el origen"
# Última comprobación, ya desde la ruta instalada (la de confianza para la ACL).
# Si falla, salir() aparta la nueva y devuelve el respaldo.
precomprobar_lectura_llavero "$DESTINO" \
    || error "la app instalada no obtuvo acceso a la clave; se restaura la versión anterior"

trap - EXIT INT TERM
/bin/rm -rf "$TEMP_DIR"
TEMP_DIR=""
if [ "$MODO" = promover ]; then
    echo "Promoción completada: $DESTINO"
else
    echo "Instalación completada: $DESTINO"
fi
echo "Versión instalada: $(version_bundle "$DESTINO") (compilación $(compilacion_bundle "$DESTINO"))"
if [ -n "$RESPALDO" ]; then
    echo "Versión anterior conservada: $RESPALDO"
    echo "Para volver a ella: scripts/instalar.sh --revertir"
fi
