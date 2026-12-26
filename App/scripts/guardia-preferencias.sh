#!/bin/sh
# guardia-preferencias.sh — prueba guardián
#
# Ejecuta la suite Swift completa y compara, antes y después, TODOS los plists de
# ~/Library/Preferences por nombre, tamaño, fecha de modificación y hash SHA-256.
# Así detecta plists nuevos y también escrituras sobre plists que ya existían
# (el dominio estándar del proceso de pruebas, el de la app, etc.).
#
# Atribución en un Mac compartido (otras unidades escriben a la vez):
#   · PROCESO (falla): nuevo, modificado o eliminado el dominio del propio proceso
#     de pruebas (`swiftpm-testing-helper`, `xctest`, `otest`, `com.apple.dt.xctest*`)
#     o un dominio fijo de ranura que crea `DefaultsDePrueba.fijo`
#     (`*.pruebas.organizacion.*`, `*sesion-r6-09-*`). Ese dominio lo comparten todos
#     los procesos de pruebas del Mac: si durante la ronda se ve otro proceso de
#     pruebas, la ronda es NO CONCLUYENTE (salida 4) y se repite en una ventana
#     tranquila (la guardia espera a que no haya otros antes de empezar).
#   · AJENO (informativo): cualquier otro cambio. Se lista con nombre y no hace
#     fallar la guardia: no es atribuible a esta suite (el proceso de pruebas solo
#     puede escribir su dominio y los que cree con `fijo`).
#
# Aislamiento del dominio estándar: `swift test` lanza `swiftpm-testing-helper`, cuyo
# dominio estándar comparten todas las suites del Mac, así que sus cambios no se
# pueden atribuir. La guardia compila con `swift build --build-tests` (con el
# límite de tiempo y el --scratch-path de siempre) y ejecuta ella misma el helper
# de Swift Testing sobre cada bundle `.xctest`, con `CFProcessPath` renombrando el
# proceso a `guardia-preferencias-proceso`: todo lo que la suite escriba en
# `UserDefaults.standard` cae en `guardia-preferencias-proceso.plist`, exclusivo de
# esta ejecución. Un test comprueba que el renombrado surtió efecto.
# `GUARDIA_MODO=swift-test` ejecuta en su lugar `swift test` tal cual (sin
# aislamiento: los dominios compartidos solo se pueden valorar con los avisos de
# arriba).
#
# Uso: scripts/guardia-preferencias.sh [rondas]
#   rondas: pasadas completas de `swift test`.
# Entorno:
#   GUARDIA_TMP   directorio de trabajo (TMPDIR de SwiftPM, --scratch-path, logs
#                 y fotos). Por defecto App/.build/guardia-preferencias.
#   GUARDIA_ESPERA  segundos de espera a que cfprefsd vuelque lo pendiente (5).
#   GUARDIA_MIN_GB  espacio libre mínimo del disco de arranque (750).
#   GUARDIA_TRANQUILA  segundos máximos esperando una ventana sin otros procesos
#                 de pruebas (600).
#
# Los temporales van siempre a GUARDIA_TMP; nada al temporal del sistema.

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
APP="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd -P)"
RONDAS="${1:-2}"
case "$RONDAS" in
    ''|*[!0-9]*|0)
        echo "error: las rondas deben ser un entero mayor que 0 (ahora «$RONDAS»)." >&2
        exit 2
        ;;
esac

PREFERENCIAS="$HOME/Library/Preferences"
[ -d "$PREFERENCIAS" ] || { echo "error: no existe $PREFERENCIAS." >&2; exit 2; }

TMP="${GUARDIA_TMP:-$APP/.build/guardia-preferencias}"
ESPERA="${GUARDIA_ESPERA:-5}"
MIN_GB="${GUARDIA_MIN_GB:-750}"
TRANQUILA="${GUARDIA_TRANQUILA:-600}"
mkdir -p "$TMP"
TMP="$(CDPATH= cd -- "$TMP" && pwd -P)"

# Las pruebas con un dominio real (DominioRealTemporal) deben vivir bajo TMP.
export TMPDIR="$TMP"
export BRIDA_PRUEBAS_TMP_PREFIJO="$TMP"
# La presión de memoria de las pruebas se fija en normal, no la del Mac.
export BRIDA_PRESION_PRUEBA=1
# Dominio propio del proceso de pruebas: el estándar de un proceso sin bundle se
# llama como el proceso (`swiftpm-testing-helper`, que comparten TODAS las suites
# del Mac). `CFProcessPath` renombra el proceso de cara a CFPreferences, así que
# cualquier escritura en `UserDefaults.standard` de esta suite cae en
# `$DOMINIO_PROCESO.plist` y es atribuible sin ambigüedad.
DOMINIO_PROCESO="guardia-preferencias-proceso"
CFPROCESO="$TMP/$DOMINIO_PROCESO"
export GUARDIA_DOMINIO_PROCESO="$DOMINIO_PROCESO"

disco_libre_gb() {
    df -kP / | awk 'NR==2 { printf "%d", $4 * 1024 / 1000000000 }'
}

comprobar_disco() {
    libre="$(disco_libre_gb)"
    echo "  disco de arranque libre: ${libre} GB (mínimo ${MIN_GB} GB)"
    if [ "$libre" -lt "$MIN_GB" ]; then
        echo "error: el disco de arranque bajó de ${MIN_GB} GB libres; algo escribe en él." >&2
        exit 3
    fi
}

# Foto: nombre<TAB>tamaño<TAB>mtime<TAB>sha256 (ordenada por nombre).
foto() {
    destino="$1"
    : > "$destino.tmp"
    find "$PREFERENCIAS" -maxdepth 1 -type f -name '*.plist' -print0 2>/dev/null \
        | xargs -0 stat -f '%N%t%z%t%m' 2>/dev/null \
        | LC_ALL=C sort > "$destino.meta" || true
    find "$PREFERENCIAS" -maxdepth 1 -type f -name '*.plist' -print0 2>/dev/null \
        | xargs -0 shasum -a 256 2>/dev/null \
        | awk '{ h=$1; $1=""; sub(/^ +/, ""); print $0 "\t" h }' \
        | LC_ALL=C sort > "$destino.hash" || true
    # Une por ruta completa; si un archivo desapareció entre pasadas, se omite.
    LC_ALL=C join -t "$(printf '\t')" -j 1 "$destino.meta" "$destino.hash" 2>/dev/null \
        | sed "s#^$PREFERENCIAS/##" > "$destino" || true
    rm -f "$destino.tmp" "$destino.meta" "$destino.hash"
}

es_estricto() {
    base="${1%.plist}"
    case "$base" in
        "$DOMINIO_PROCESO"|*.pruebas.organizacion.*|*sesion-r6-09-*)
            return 0 ;;
    esac
    return 1
}

es_dominio_compartido() {
    base="${1%.plist}"
    case "$base" in
        swiftpm-testing-helper|xctest|otest|com.apple.dt.xctest*) return 0 ;;   # no es de esta suite
    esac
    return 1
}

# Claves (solo nombres) de un dominio, ordenadas; vacío si no existe.
claves_de() {
    [ -f "$PREFERENCIAS/$1.plist" ] || return 0
    plutil -convert json -o - "$PREFERENCIAS/$1.plist" 2>/dev/null \
        | /usr/bin/python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
except Exception:
    d={}
v=lambda x: __import__("hashlib").sha256(json.dumps(x,sort_keys=True).encode()).hexdigest()[:12]
[print(k+"\t"+v(x)) for k,x in sorted(d.items())]' 2>/dev/null || true
}

# ¿Aparece la clave (o su prefijo antes del primer punto) como literal en el código?
clave_en_el_codigo() {
    clave="$1"
    grep -rqF -- "\"$clave" "$APP/Sources" "$APP/Tests" --include='*.swift' 2>/dev/null && return 0
    grep -rqF -- "\"${clave%%.*}." "$APP/Sources" "$APP/Tests" --include='*.swift' 2>/dev/null && return 0
    return 1
}

# Procesos de pruebas que no cuelgan de $1 (el `swift test` de esta guardia).
otros_procesos_de_pruebas() {
    raiz="${1:-0}"
    ps -axo pid=,ppid=,comm= | awk -v raiz="$raiz" '
        { pid[$1]=$1; padre[$1]=$2; n=split($3, partes, "/"); nombre[$1]=partes[n] }
        END {
            for (p in pid) {
                if (nombre[p] != "swiftpm-testing-helper" && nombre[p] != "xctest") continue
                q = p; propio = 0
                while (q in padre && q != 0 && q != 1) { if (q == raiz) { propio = 1; break } q = padre[q] }
                if (!propio) print p
            }
        }'
}

esperar_ventana_tranquila() {
    limite="$TRANQUILA"; t=0
    while [ -n "$(otros_procesos_de_pruebas 0)" ]; do
        [ "$t" -lt "$limite" ] || { echo "  aviso: otros procesos de pruebas siguen activos tras ${limite} s." >&2; return 1; }
        [ "$t" -ne 0 ] || echo "  esperando una ventana sin otros procesos de pruebas…"
        sleep 5; t=$((t + 5))
    done
}

ejecutar_suite() {
    cd "$APP"
    if [ "${GUARDIA_MODO:-aislado}" = "swift-test" ]; then
        timeout -k 20 2400 swift test --scratch-path "$TMP/scratch"
        return
    fi
    (unset CFProcessPath; timeout -k 20 2400 swift build --build-tests --scratch-path "$TMP/scratch") || return 1
    helper="$(dirname "$(xcrun --find swift 2>/dev/null)")/../libexec/swift/pm/swiftpm-testing-helper"
    [ -x "$helper" ] || { echo "error: no encuentro swiftpm-testing-helper en $helper" >&2; return 1; }
    dev="$(xcrun --show-sdk-platform-path 2>/dev/null)/Developer"
    # Enlace con el nombre del dominio propio hacia el helper real: la identidad de
    # firma del proceso sigue siendo la del helper.
    ln -sf "$helper" "$CFPROCESO"
    estado=0
    for bundle in "$TMP"/scratch/out/Products/Debug/*.xctest; do
        [ -d "$bundle" ] || continue
        binario="$bundle/Contents/MacOS/$(basename "$bundle" .xctest)"
        timeout -k 20 2400 env \
            CFProcessPath="$CFPROCESO" \
            DYLD_FRAMEWORK_PATH="$dev/Library/Frameworks:$dev/Library/PrivateFrameworks" \
            DYLD_LIBRARY_PATH="$TMP/scratch/out/Products/Debug:$dev/usr/lib" \
            "$helper" --test-bundle-path "$binario" "$binario" --testing-library swift-testing \
            || estado=1
    done
    return "$estado"
}

fallo=0
inconcluyente=0
ronda=1
while [ "$ronda" -le "$RONDAS" ]; do
    echo "· Ronda $ronda"
    comprobar_disco
    log="$TMP/pruebas-$ronda.log"

    esperar_ventana_tranquila || true
    : > "$TMP/concurrentes-$ronda.txt"
    foto "$TMP/antes-$ronda.tsv"
    claves_de "$DOMINIO_PROCESO" > "$TMP/claves-antes-$ronda.tsv"
    antes="$(wc -l < "$TMP/antes-$ronda.tsv" | tr -d ' ')"
    echo "  suite completa con $antes plists de partida…"
    ejecutar_suite >"$log" 2>&1 &
    pid_suite=$!
    while kill -0 "$pid_suite" 2>/dev/null; do
        otros_procesos_de_pruebas "$pid_suite" >> "$TMP/concurrentes-$ronda.txt" || true
        sleep 1
    done
    if ! wait "$pid_suite"; then
        echo "error: la suite falló o agotó el tiempo en la ronda $ronda (log: $log)." >&2
        grep -E "error:|failed|Fallo|✘" "$log" | tail -20 >&2 || true
        exit 1
    fi
    concurrentes="$(sort -u "$TMP/concurrentes-$ronda.txt" | wc -l | tr -d ' ')"
    # cfprefsd vuelca de forma diferida: se espera antes de la foto final.
    sleep "$ESPERA"
    foto "$TMP/despues-$ronda.tsv"
    claves_de "$DOMINIO_PROCESO" > "$TMP/claves-despues-$ronda.tsv"
    despues="$(wc -l < "$TMP/despues-$ronda.tsv" | tr -d ' ')"

    cut -f1 "$TMP/antes-$ronda.tsv"   > "$TMP/n-antes-$ronda.txt"
    cut -f1 "$TMP/despues-$ronda.tsv" > "$TMP/n-despues-$ronda.txt"
    nuevos="$(LC_ALL=C comm -13 "$TMP/n-antes-$ronda.txt" "$TMP/n-despues-$ronda.txt")"
    eliminados="$(LC_ALL=C comm -23 "$TMP/n-antes-$ronda.txt" "$TMP/n-despues-$ronda.txt")"
    # Modificados: mismo nombre, distinto tamaño, mtime o hash.
    modificados="$(LC_ALL=C join -t "$(printf '\t')" -j 1 "$TMP/antes-$ronda.tsv" "$TMP/despues-$ronda.tsv" \
        | awk -F '\t' '$2!=$5 || $3!=$6 || $4!=$7 { print $1 " [" ($4!=$7 ? "contenido" : "solo fecha/tamaño") "]" }')"

    estrictos=0
    : > "$TMP/estrictos-$ronda.txt"; : > "$TMP/ajenos-$ronda.txt"; : > "$TMP/inconcluyentes-$ronda.txt"; : > "$TMP/claves-cambiadas-$ronda.txt"
    clasificar() { # etiqueta, lista
        etiqueta="$1"; lista="$2"
        [ -n "$lista" ] || return 0
        printf '%s\n' "$lista" | while IFS= read -r linea; do
            nombre="${linea%% \[*}"
            if es_estricto "$nombre"; then
                if es_dominio_compartido "$nombre" && [ "$concurrentes" -ne 0 ]; then
                    # Claves que cambiaron (nuevas, borradas o con otro valor).
                    cambiadas="$( { cat "$TMP/claves-antes-$ronda.tsv"; cat "$TMP/claves-despues-$ronda.tsv"; } \
                        | LC_ALL=C sort | uniq -u | cut -f1 | LC_ALL=C sort -u)"
                    propias=""
                    for c in $cambiadas; do
                        clave_en_el_codigo "$c" && propias="$propias $c"
                    done
                    echo "    claves cambiadas en $nombre: ${cambiadas:-(ninguna)}" >> "$TMP/claves-cambiadas-$ronda.txt"
                    if [ -n "$propias" ]; then
                        printf '%s\t%s [claves del código:%s]\n' "$etiqueta" "$linea" "$propias" >> "$TMP/inconcluyentes-$ronda.txt"
                    else
                        printf '%s\t%s [claves de otros procesos]\n' "$etiqueta" "$linea" >> "$TMP/ajenos-$ronda.txt"
                    fi
                else
                    printf '%s\t%s\n' "$etiqueta" "$linea" >> "$TMP/estrictos-$ronda.txt"
                fi
            else
                printf '%s\t%s\n' "$etiqueta" "$linea" >> "$TMP/ajenos-$ronda.txt"
            fi
        done
    }
    clasificar nuevo "$nuevos"
    clasificar modificado "$modificados"
    clasificar eliminado "$eliminados"
    estrictos="$(wc -l < "$TMP/estrictos-$ronda.txt" | tr -d ' ')"
    ajenos="$(wc -l < "$TMP/ajenos-$ronda.txt" | tr -d ' ')"
    inconcluyentes="$(wc -l < "$TMP/inconcluyentes-$ronda.txt" | tr -d ' ')"

    echo "  antes=$antes despues=$despues · atribuibles a la suite: $estrictos · ajenos (informativo): $ajenos · procesos de pruebas ajenos vistos: $concurrentes"
    if [ "$inconcluyentes" -ne 0 ]; then
        echo "  NO CONCLUYENTE: cambió un dominio compartido con otros procesos de pruebas:" >&2
        sed 's/^/    /' "$TMP/inconcluyentes-$ronda.txt" >&2
        inconcluyente=1
    fi
    if [ "$estrictos" -ne 0 ]; then
        echo "  ATRIBUIBLES (nuevos/modificados/eliminados):" >&2
        sed 's/^/    /' "$TMP/estrictos-$ronda.txt" >&2
        fallo=1
    fi
    if [ "$ajenos" -ne 0 ]; then
        echo "  ajenos, no atribuibles a esta suite (primeros 15 de $ajenos):"
        head -15 "$TMP/ajenos-$ronda.txt" | sed 's/^/    /'
    fi
    grep -E "Test run with .* (passed|failed)" "$log" | sed 's/^/  /' || true
    ronda=$((ronda + 1))
done

if [ "$fallo" -eq 0 ] && [ "$inconcluyente" -ne 0 ]; then
    echo "NO CONCLUYENTE: se vieron otros procesos de pruebas y cambió un dominio compartido; repite la guardia." >&2
    exit 4
fi
[ "$fallo" -eq 0 ] || {
    echo "FALLO: la suite crea o modifica plists atribuibles en ~/Library/Preferences." >&2
    exit 1
}

echo "BIEN: $RONDAS rondas completas con 0 plists atribuibles nuevos o modificados (hash, tamaño y fecha)."
