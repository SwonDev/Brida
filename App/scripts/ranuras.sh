#!/bin/sh
# ranuras.sh — carriles paralelos de captura de Brida
#
# Un solo candado (BRIDA_BUILDS/capturas.lock) serializaba todas las capturas. Aquí cada ranura tiene
# identidad, candado, almacén y ventana propios, y N ranuras corren a la vez:
#
#   ranura  bundle id                                  app                                candado
#   1       <base>.pruebas          Brida Pruebas.app                  capturas.lock     (antiguo)
#   2       <base>.pruebas.2        Brida Pruebas 2.app                capturas-2.lock
#   3       <base>.pruebas.3        Brida Pruebas 3.app                capturas-3.lock
#
# La ranura 1 conserva el bundle y el candado antiguos a propósito: las capturas en curso siguen
# funcionando y comparten candado con la ranura 1 nueva, así que nunca hay dos capturadores sobre la
# misma app. Con RANURAS_BUNDLE1 y RANURAS_APP1 se puede repaquetar la ranura 1 como .1 sin cambiar la
# regla.
#
# Exclusividad total (consumo y mediciones): `ranura_tomar_global` toma la
# puerta y TODAS las ranuras; mientras la mantiene, ninguna asignación nueva
# empieza y espera a que terminen las capturas en curso.
#
# Uso desde otro script (carga primero rutas-brida.sh; siempre en el shell
# principal, nunca en $(...)):
#   . "$ROOT/scripts/ranuras.sh"
#   ranura_asignar            # fija RANURA, RANURA_BUNDLE, RANURA_APP, RANURA_CANDADO, RANURA_ALMACEN
#   ranura_soltar             # al salir
#   ranura_tomar_global       # mediciones: bloquea todas las ranuras
#   ranura_soltar_global
#
# Prueba en seco (no lanza apps, no envía eventos, usa un volumen temporal):
#   ranuras.sh autocomprobacion
#
# Nunca LaunchAgents, nunca atajos globales, nunca secretos en la salida.

# Carpeta de esta biblioteca: la autocomprobación la usa para lanzar sus hijos.
_RANURAS_LIB_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE:-$0}")" && pwd -P)"
if [ -z "${BRIDA_BUILDS:-}" ] || [ -z "${BRIDA_TMP:-}" ]; then
    _RANURAS_SOURCE="${BASH_SOURCE:-$0}"
    _RANURAS_DIR="$(CDPATH= cd -- "$(dirname -- "$_RANURAS_SOURCE")" && pwd -P)"
    _RANURAS_PROJECT_ROOT="$(CDPATH= cd -- "$_RANURAS_DIR/../.." && pwd -P)"
    BRIDA_PROJECT_ROOT="${BRIDA_PROJECT_ROOT:-$_RANURAS_PROJECT_ROOT}"
    . "$_RANURAS_DIR/rutas-brida.sh"
    unset _RANURAS_SOURCE _RANURAS_DIR _RANURAS_PROJECT_ROOT
fi

. "$_RANURAS_LIB_DIR/identificador.sh"
RANURAS_BASE_ID="${RANURAS_BASE_ID:-$BRIDA_IDENTIFICADOR.pruebas}"
# Identidad de la ranura 1: el bundle antiguo por compatibilidad. Si se
# repaqueta como .1, exporta RANURAS_BUNDLE1=<base>.pruebas.1
# y RANURAS_APP1=«…/Brida Pruebas 1.app».
RANURAS_BUNDLE1="${RANURAS_BUNDLE1:-$RANURAS_BASE_ID}"
RANURAS_APPS="${RANURAS_APPS:-$HOME/Applications}"
RANURAS_APP1="${RANURAS_APP1:-$RANURAS_APPS/Brida Pruebas.app}"
RANURAS_VOLUMEN="${RANURAS_VOLUMEN:-$BRIDA_BUILDS}"
RANURAS="${RANURAS:-3}"
RANURAS_TIMEOUT="${RANURAS_TIMEOUT:-1200}"
# PID dueño de los candados: el del shell que carga la biblioteca, también si
# la función se ejecuta dentro de un subshell (p. ej. un trap delegado).
RANURAS_PID="$$"

ranura_total() {
    case "${RANURAS:-}" in
        1|2|3|4|5|6|7|8|9|10|11|12) printf '%s' "$RANURAS" ;;
        *)
            echo "error: RANURAS debe ser un entero de 1 a 12 (ahora «${RANURAS:-}»)." >&2
            return 2 ;;
    esac
}

ranura_exigir() {
    _n="${1:-}"
    case "$_n" in
        ''|*[!0-9]*)
            echo "error: la ranura debe ser un número (ahora «${_n}»)." >&2
            return 2 ;;
    esac
    _total="$(ranura_total)" || return 2
    if [ "$_n" -lt 1 ] || [ "$_n" -gt "$_total" ]; then
        echo "error: ranura $_n fuera de 1..$_total." >&2
        return 2
    fi
    return 0
}

# ranura_bundle <n> — bundle id estable de la ranura.
ranura_bundle() {
    ranura_exigir "$1" || return 2
    if [ "$1" -eq 1 ]; then
        printf '%s' "$RANURAS_BUNDLE1"
    else
        printf '%s.%s' "$RANURAS_BASE_ID" "$1"
    fi
}

# ranura_app <n> — ruta del bundle de la ranura.
ranura_app() {
    ranura_exigir "$1" || return 2
    if [ "$1" -eq 1 ]; then
        printf '%s' "$RANURAS_APP1"
    else
        printf '%s/Brida Pruebas %s.app' "$RANURAS_APPS" "$1"
    fi
}

# ranura_candado <n> — la ranura 1 usa el candado antiguo (compatibilidad).
ranura_candado() {
    ranura_exigir "$1" || return 2
    ranura_candado_sin_limite "$1"
}

# ranura_candado_sin_limite <n> — candado de cualquier ranura 1..RANURAS_MAXIMO,
# sin mirar RANURAS. Lo usan la exclusividad total y la limpieza de candados.
ranura_candado_sin_limite() {
    if [ "$1" -eq 1 ]; then
        printf '%s/capturas.lock' "$RANURAS_VOLUMEN"
    else
        printf '%s/capturas-%s.lock' "$RANURAS_VOLUMEN" "$1"
    fi
}

# Puerta de asignación: se toma un instante para elegir ranura y la retiene la
# exclusividad global mientras dura una medición.
ranura_puerta() {
    printf '%s/capturas-puerta.lock' "$RANURAS_VOLUMEN"
}

# ranura_almacen <n> — contenedor de datos de la app para esa ranura.
ranura_almacen() {
    ranura_exigir "$1" || return 2
    printf '%s/ranuras/%s/almacen' "$RANURAS_VOLUMEN" "$1"
}

# ranura_desplazamiento <n> — separación de la ventana para que no se solapen.
ranura_desplazamiento() {
    ranura_exigir "$1" || return 2
    printf '%s' "$(( ( $1 - 1 ) * 24 ))"
}

# ranura_tipo_sistema_archivo <ruta> — tipo de sistema de archivos del destino
# resuelto (apfs, hfs, smbfs, nfs…). En macOS `stat -f %T` devuelve el tipo de
# archivo, no el del sistema de archivos; el tipo que interesa es el que publica
# `mount` (f_fstypename), el mismo que leerá con statfs. Inyectable en pruebas
# con RANURAS_TIPO_FS_PRUEBA (p. ej. smbfs).
ranura_tipo_sistema_archivo() {
    if [ -n "${RANURAS_TIPO_FS_PRUEBA:-}" ]; then
        printf '%s' "$RANURAS_TIPO_FS_PRUEBA"
        return 0
    fi
    /sbin/mount | /usr/bin/awk -v ruta="$1" '
        {
            i = index($0, " on ")
            if (i == 0) next
            resto = substr($0, i + 4)
            j = index(resto, " (")
            if (j == 0) next
            punto = substr(resto, 1, j - 1)
            gsub(/\\040/, " ", punto)
            if (ruta != punto && !(punto == "/" || (length(ruta) > length(punto) && substr(ruta, 1, length(punto)) == punto && substr(ruta, length(punto) + 1, 1) == "/"))) next
            if (length(punto) >= length(mejor)) {
                mejor = punto
                k = index(resto, "(")
                split(substr(resto, k + 1), partes, ",")
                tipo = partes[1]
                gsub(/^[ \t]+|[ \t]+$/, "", tipo)
            }
        }
        END { if (tipo == "") exit 1; print tipo }'
}

ranura_volumen_listo() {
    # Un almacén local de pruebas bajo el árbol de builds (p. ej. $BRIDA_BUILDS/ranuras)
    # es válido aunque esté en el disco interno. Se rechazan las rutas peligrosas: la
    # raíz, la carpeta personal, cualquier ruta del disco interno fuera de builds y
    # cualquier sistema de archivos no local (smbfs, afpfs, nfs, webdav, cifs…), que
    # es también lo que excluye los volúmenes de red del usuario.
    local volumen_resuelto builds_resuelto home_resuelto dispositivo dispositivo_raiz tipo_fs
    if [ ! -d "$RANURAS_VOLUMEN" ]; then
        echo "error: falta el volumen de artefactos $RANURAS_VOLUMEN." >&2
        return 1
    fi
    volumen_resuelto="$(CDPATH= cd -- "$RANURAS_VOLUMEN" 2>/dev/null && pwd -P)" || {
        echo "error: no se pudo resolver el volumen de artefactos $RANURAS_VOLUMEN." >&2
        return 1
    }
    if [ "$volumen_resuelto" = "/" ]; then
        echo "error: RANURAS_VOLUMEN no puede ser la raíz del sistema." >&2
        return 1
    fi
    if [ -n "${HOME:-}" ]; then
        home_resuelto="$(CDPATH= cd -- "$HOME" 2>/dev/null && pwd -P)" || home_resuelto="$HOME"
        if [ "$volumen_resuelto" = "$home_resuelto" ]; then
            echo "error: RANURAS_VOLUMEN no puede ser la carpeta personal ($volumen_resuelto); usa $BRIDA_BUILDS/ranuras." >&2
            return 1
        fi
    fi
    tipo_fs="$(ranura_tipo_sistema_archivo "$volumen_resuelto" 2>/dev/null)" || tipo_fs=""
    case "$(printf '%s' "$tipo_fs" | /usr/bin/tr '[:upper:]' '[:lower:]')" in
        apfs|hfs|hfsplus|exfat|msdos|msdosfs|fat|fat32|ntfs|udf|cd9660|iso9660) ;;
        *)
            echo "error: el almacén de artefactos $volumen_resuelto está en un sistema de archivos no local («${tipo_fs:-desconocido}»); usa un volumen local." >&2
            return 1
            ;;
    esac
    dispositivo="$(/usr/bin/stat -f %d "$volumen_resuelto" 2>/dev/null)"
    dispositivo_raiz="$(/usr/bin/stat -f %d / 2>/dev/null)"
    if [ -n "$dispositivo" ] && [ -n "$dispositivo_raiz" ] \
            && [ "$dispositivo" = "$dispositivo_raiz" ]; then
        builds_resuelto=""
        if [ -n "${BRIDA_BUILDS:-}" ]; then
            builds_resuelto="$(CDPATH= cd -- "$BRIDA_BUILDS" 2>/dev/null && pwd -P)" || builds_resuelto=""
        fi
        if [ -z "$builds_resuelto" ]; then
            echo "error: falta BRIDA_BUILDS para validar el almacén local $volumen_resuelto." >&2
            return 1
        fi
        case "$volumen_resuelto/" in
            "$builds_resuelto"/*) ;;
            *)
                echo "error: el almacén local $volumen_resuelto no está dentro del árbol de builds ($builds_resuelto); usa $BRIDA_BUILDS/ranuras o un volumen externo." >&2
                return 1
                ;;
        esac
    fi
    return 0
}

# ranura_fijar <n> — resuelve las rutas de la ranura y las exporta a los hijos.
ranura_fijar() {
    ranura_exigir "$1" || return 2
    RANURA="$1"
    RANURA_BUNDLE="$(ranura_bundle "$RANURA")" || return 2
    RANURA_APP="$(ranura_app "$RANURA")" || return 2
    RANURA_CANDADO="$(ranura_candado "$RANURA")" || return 2
    RANURA_ALMACEN="$(ranura_almacen "$RANURA")" || return 2
    RANURA_DESPLAZAMIENTO="$(ranura_desplazamiento "$RANURA")" || return 2
    # La guardia de shell y la de Swift reciben el destino exacto de ESTA ranura.
    GUARDIA_BUNDLE_ESPERADO="$RANURA_BUNDLE"
    GUARDIA_APP_ESPERADA="$RANURA_APP"
    BRIDA_BUNDLE_ESPERADO="$RANURA_BUNDLE"
    CANDADO="$RANURA_CANDADO"
    export RANURA RANURA_BUNDLE RANURA_APP RANURA_CANDADO RANURA_ALMACEN \
           RANURA_DESPLAZAMIENTO GUARDIA_BUNDLE_ESPERADO GUARDIA_APP_ESPERADA \
           BRIDA_BUNDLE_ESPERADO CANDADO
    return 0
}

# ranura_heredada — el padre ya tomó la ranura y el hijo no debe tomarla.
ranura_heredada() {
    [ -n "${RANURA:-}" ] && [ "${RANURA}" != auto ] && [ "${OMITIR_CANDADO:-}" = 1 ]
}

# --- Candados ---------------------------------------------------------------

# ranura_tomar_candado_archivo <archivo> [intentos] [paso_segundos]
ranura_tomar_candado_archivo() {
    _archivo="$1"
    _limite="${2:-$RANURAS_TIMEOUT}"
    _paso="${3:-1}"
    _esperas=0
    while ! _ranura_probar_candado "$_archivo"; do
        if [ "$_esperas" -eq 0 ]; then
            echo "Esperando la ranura: $_archivo.pid" >&2
        fi
        _esperas=$((_esperas + 1))
        if [ "$_esperas" -ge "$_limite" ]; then
            echo "error: timeout esperando $_archivo.pid (¿otra captura sigue viva?)." >&2
            return 3
        fi
        sleep "$_paso"
    done
    return 0
}

# _ranura_inicio_proceso <pid> — hora de inicio del proceso, normalizada. Con el
# PID, identifica si un candado sigue siendo de quien lo tomó (PID reutilizado).
_ranura_inicio_proceso() {
    ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' | sed 's/^ //;s/ $//'
}

# _ranura_candado_vivo <archivo> — 0 si el dueño del candado existe y es el mismo
# proceso que lo tomó. Sin marca de hora (escritura en curso) se respeta el PID.
_ranura_candado_vivo() {
    _dueno_pid="$(cat "$1.pid" 2>/dev/null || true)"
    [ -n "$_dueno_pid" ] || return 1
    kill -0 "$_dueno_pid" 2>/dev/null || return 1
    [ -f "$1.inicio" ] || return 0
    [ "$(cat "$1.inicio")" = "$(_ranura_inicio_proceso "$_dueno_pid")" ]
}

# _ranura_probar_candado <archivo> — intenta tomar el candado sin esperar. Antes
# quita un candado obsoleto (dueño muerto o PID reutilizado). Al tomarlo guarda la
# hora de inicio del proceso para detectar reutilizaciones.
_ranura_probar_candado() {
    if [ -f "$1.pid" ] && ! _ranura_candado_vivo "$1"; then
        rm -f "$1.pid" "$1.inicio"
    fi
    if /usr/bin/shlock -f "$1.pid" -p "$RANURAS_PID" 2>/dev/null; then
        _ranura_inicio="$(_ranura_inicio_proceso "$RANURAS_PID")"
        if [ -n "$_ranura_inicio" ]; then
            printf '%s\n' "$_ranura_inicio" > "$1.inicio"
        fi
        return 0
    fi
    return 1
}

# _ranura_tomar_con_puerta <candado> — toma el candado solo si la puerta está libre
# en ese instante: nunca se espera con la puerta tomada.
_ranura_tomar_con_puerta() {
    _puerta_c="$(ranura_puerta)"
    _ranura_probar_candado "$_puerta_c" || return 1
    _ranura_probar_candado "$1"
    _ranura_rc=$?
    ranura_soltar_archivo "$_puerta_c"
    return $_ranura_rc
}

# _ranura_candado_de_antecesor <candado> — 0 si el candado lo tiene este proceso o
# uno de sus antecesores (RANURA heredada de un dueño que sigue vivo).
_ranura_candado_de_antecesor() {
    _dueno_a="$(cat "$1.pid" 2>/dev/null || true)"
    [ -n "$_dueno_a" ] && _ranura_candado_vivo "$1" && ranura_es_antecesor "$_dueno_a"
}

# ranura_soltar_archivo <candado> — quita el candado solo si lo tiene este
# proceso: nunca borra el de un dueño ajeno.
ranura_soltar_archivo() {
    [ -n "${1:-}" ] || return 0
    if [ "$(cat "$1.pid" 2>/dev/null)" = "$RANURAS_PID" ]; then
        rm -f "$1.pid" "$1.inicio"
    fi
}

# ranura_tomar <n> [segundos] — toma una ranura concreta; espera hasta el plazo sin
# retener la puerta. Si el candado ya lo tiene un antecesor vivo (RANURA heredada),
# la acepta sin esperar: no es un candado propio y no se suelta.
ranura_tomar() {
    _n="$1"
    _limite="${2:-$RANURAS_TIMEOUT}"
    ranura_volumen_listo || return 3
    _candado="$(ranura_candado "$_n")" || return 2
    _fin=$(( $(date +%s) + _limite ))
    _avisado=0
    while :; do
        if _ranura_candado_de_antecesor "$_candado"; then
            ranura_fijar "$_n" || return 2
            RANURA_TOMADA=0
            return 0
        fi
        if _ranura_tomar_con_puerta "$_candado"; then
            ranura_fijar "$_n" || { ranura_soltar_archivo "$_candado"; return 2; }
            RANURA_TOMADA=1
            return 0
        fi
        if [ "$(date +%s)" -ge "$_fin" ]; then
            echo "error: timeout esperando $_candado.pid (¿otra captura sigue viva?)." >&2
            return 3
        fi
        if [ "$_avisado" -eq 0 ]; then
            echo "Esperando la ranura: $_candado.pid" >&2
            _avisado=1
        fi
        sleep 0.2
    done
}

# ranura_cerrar_barra — cierra el ayudante de barra de ESTA ranura: envía TERM (y KILL si no
# sale) solo a los PIDs que ejecutan el BridaBarra dentro de su propia app y, después, da de
# baja su etiqueta de launchd. Nunca un patrón amplio ni la barra del usuario: la etiqueta se
# acepta solo si es de una copia de prueba.
ranura_cerrar_barra() {
    [ -n "${RANURA_APP:-}" ] && [ -n "${RANURA_BUNDLE:-}" ] || return 0
    _rb_etiqueta="$RANURA_BUNDLE.barra"
    case "$_rb_etiqueta" in
        "$RANURAS_BASE_ID.barra"|"$RANURAS_BASE_ID".[1-9].barra|"$RANURAS_BASE_ID".1[0-2].barra) ;;
        *) unset _rb_etiqueta; return 0 ;;
    esac
    _rb_ayudante="$RANURA_APP/Contents/Library/LoginItems/BridaBarra.app"
    for _rb_pid in $(ranura_pids_de_app "$_rb_ayudante"); do
        kill -TERM "$_rb_pid" 2>/dev/null || true
    done
    _rb_i=0
    while [ -n "$(ranura_pids_de_app "$_rb_ayudante")" ] && [ "$_rb_i" -lt 25 ]; do
        sleep 0.2
        _rb_i=$((_rb_i + 1))
    done
    for _rb_pid in $(ranura_pids_de_app "$_rb_ayudante"); do
        kill -KILL "$_rb_pid" 2>/dev/null || true
    done
    if launchctl list | awk -v e="$_rb_etiqueta" '$3 == e { f = 1 } END { exit f ? 0 : 1 }'; then
        launchctl bootout "gui/$(id -u)/$_rb_etiqueta" >/dev/null 2>&1 || true
    fi
    unset _rb_etiqueta _rb_ayudante _rb_pid _rb_i
}

# ranura_soltar — cierra las instancias que este proceso registró en su ranura, el
# ayudante de barra de esa ranura y libera el candado. No toca instancias ni candados
# de otros dueños.
ranura_soltar() {
    if [ -n "${RANURA_CANDADO:-}" ]; then
        ranura_cerrar_registradas "$RANURA_CANDADO"
        ranura_cerrar_barra
        ranura_soltar_archivo "$RANURA_CANDADO"
    fi
    RANURA_TOMADA=0
}

# ranura_elegir_libre — sondea y deja libre la primera ranura sin candado y con
# app empaquetada; si ninguna la tiene, la primera sin candado. Pensada para
# empaquetar y verificar (no lanza la app); la reserva real la hace
# ranura_asignar. Hay una carrera mínima entre sondear y empaquetar.
ranura_elegir_libre() {
    ranura_volumen_listo || return 3
    _total="$(ranura_total)" || return 2
    _primera_libre=""
    _i=1
    while [ "$_i" -le "$_total" ]; do
        _candado="$(ranura_candado "$_i")"
        if _ranura_probar_candado "$_candado"; then
            ranura_soltar_archivo "$_candado"
            if [ -d "$(ranura_app "$_i")" ]; then
                printf '%s' "$_i"
                return 0
            fi
            [ -n "$_primera_libre" ] || _primera_libre="$_i"
        fi
        _i=$((_i + 1))
    done
    if [ -n "$_primera_libre" ]; then
        printf '%s' "$_primera_libre"
        return 0
    fi
    echo "error: no hay ranura libre (1..$_total ocupadas)." >&2
    return 3
}

# ranura_asignar [segundos] — respeta RANURA explícita o toma la primera libre.
ranura_asignar() {
    _limite="${1:-$RANURAS_TIMEOUT}"
    ranura_volumen_listo || return 3
    if [ -n "${RANURA:-}" ] && [ "${RANURA}" != auto ]; then
        ranura_tomar "$RANURA" "$_limite"
        return $?
    fi
    _puerta="$(ranura_puerta)"
    ranura_tomar_candado_archivo "$_puerta" "$((_limite * 5))" 0.2 || return 3
    _total="$(ranura_total)" || { ranura_soltar_archivo "$_puerta"; return 2; }
    _elegida=""
    _primera_libre=""
    _i=1
    while [ "$_i" -le "$_total" ]; do
        _candado="$(ranura_candado "$_i")"
        if _ranura_probar_candado "$_candado"; then
            if [ -d "$(ranura_app "$_i")" ]; then
                # Una app abierta no es una ranura libre para pruebas UI:
                # XCTest podría adjuntarse a una instancia que no lanzó.
                if ranura_app_viva "$(ranura_app "$_i")"; then
                    ranura_soltar_archivo "$_candado"
                else
                    _elegida="$_i"
                    break
                fi
            else
                # Sin app empaquetada no sirve para capturar: se prefiere otra.
                ranura_soltar_archivo "$_candado"
                [ -n "$_primera_libre" ] || _primera_libre="$_i"
            fi
        fi
        _i=$((_i + 1))
    done
    if [ -z "$_elegida" ] && [ -n "$_primera_libre" ]; then
        _candado="$(ranura_candado "$_primera_libre")"
        if _ranura_probar_candado "$_candado"; then
            _elegida="$_primera_libre"
        fi
    fi
    ranura_soltar_archivo "$_puerta"
    if [ -z "$_elegida" ]; then
        echo "error: las $_total ranuras están ocupadas; espera a que termine una captura." >&2
        return 3
    fi
    if ! ranura_fijar "$_elegida"; then
        ranura_soltar_archivo "$(ranura_candado "$_elegida")"
        return 2
    fi
    RANURA_TOMADA=1
    return 0
}

# --- Exclusividad total (consumo y mediciones) ------------------------------

# Una medición global cubre todas las ranuras posibles, no solo las que configure
# el llamador: una ranura en uso con RANURAS mayor que la del llamador no debe
# quedar fuera de la exclusividad.
RANURAS_MAXIMO=12
# Aviso y retención máxima de la exclusividad total, en segundos. Al llegar al
# máximo se avisa y se libera: la medición en curso ya no tiene exclusividad.
RANURAS_GLOBAL_AVISO="${RANURAS_GLOBAL_AVISO:-600}"
RANURAS_GLOBAL_RETENCION="${RANURAS_GLOBAL_RETENCION:-1800}"

# _ranura_espera_aleatoria — 0,5 a 3 s, para que dos reintentos no coincidan.
_ranura_espera_aleatoria() {
    local r ms
    r="$(od -An -N2 -tu2 /dev/urandom 2>/dev/null | tr -d ' ')"
    ms=$(( 500 + ${r:-0} % 2500 ))
    sleep "$(printf '%d.%03d' $((ms / 1000)) $((ms % 1000)))"
}

# _ranura_tomar_todas — toma TODAS las ranuras sin esperar a ninguna. Si una
# falta, suelta las que ya tomó, deja la causa en RANURAS_BLOQUEO y devuelve 1.
_ranura_tomar_todas() {
    local i candado n
    RANURAS_GLOBAL_TOMADAS=""
    i=1
    while [ "$i" -le "$RANURAS_MAXIMO" ]; do
        candado="$(ranura_candado_sin_limite "$i")"
        if ! _ranura_probar_candado "$candado"; then
            RANURAS_BLOQUEO="la ranura $i (PID $(cat "$candado.pid" 2>/dev/null || echo '?'))"
            for n in $RANURAS_GLOBAL_TOMADAS; do
                ranura_soltar_archivo "$(ranura_candado_sin_limite "$n")"
            done
            RANURAS_GLOBAL_TOMADAS=""
            return 1
        fi
        RANURAS_GLOBAL_TOMADAS="$RANURAS_GLOBAL_TOMADAS $i"
        i=$((i + 1))
    done
    return 0
}

# ranura_tomar_global [segundos] — exclusividad total, todo o nada. Toma la puerta
# una vez y la RETIENE entre reintentos (equidad: las asignaciones nuevas esperan a
# la medición). Dentro de la puerta intenta tomar todas las ranuras sin esperar;
# si falta una, suelta lo tomado, espera un tiempo aleatorio y reintenta hasta el
# plazo. Quien tiene la puerta no tiene candados, así que no bloquea a nadie más
# allá del plazo. Con todas tomadas, un vigilante avisa a RANURAS_GLOBAL_AVISO s y
# libera a RANURAS_GLOBAL_RETENCION s. Usar en el shell principal, nunca en $(...).
ranura_tomar_global() {
    local limite puerta fin
    limite="${1:-$RANURAS_TIMEOUT}"
    ranura_volumen_listo || return 3
    puerta="$(ranura_puerta)"
    fin=$(( $(date +%s) + limite ))
    RANURAS_BLOQUEO="desconocido"
    while ! _ranura_probar_candado "$puerta"; do
        RANURAS_BLOQUEO="la puerta (PID $(cat "$puerta.pid" 2>/dev/null || echo '?'))"
        if [ "$(date +%s)" -ge "$fin" ]; then
            echo "error: no se consiguió la exclusividad total en ${limite} s; bloqueada por ${RANURAS_BLOQUEO}." >&2
            return 3
        fi
        _ranura_espera_aleatoria
    done
    while ! _ranura_tomar_todas; do
        if [ "$(date +%s)" -ge "$fin" ]; then
            ranura_soltar_archivo "$puerta"
            echo "error: no se consiguió la exclusividad total en ${limite} s; bloqueada por ${RANURAS_BLOQUEO}." >&2
            return 3
        fi
        _ranura_espera_aleatoria
    done
    RANURAS_GLOBAL_PUERTA="$puerta"
    RANURAS_GLOBAL_INICIO="$(date +%s)"
    ( ranura_vigilar_global ) </dev/null >/dev/null &
    RANURAS_GLOBAL_VIGIA=$!
    return 0
}

# ranura_vigilar_global — vigilante de fondo de la exclusividad total. Sale si
# muere el dueño; avisa una vez al pasar el aviso y libera al pasar la retención.
ranura_vigilar_global() {
    local avisado edad
    avisado=0
    while :; do
        kill -0 "$RANURAS_PID" 2>/dev/null || exit 0
        edad=$(( $(date +%s) - RANURAS_GLOBAL_INICIO ))
        if [ "$avisado" -eq 0 ] && [ "$edad" -ge "$RANURAS_GLOBAL_AVISO" ]; then
            echo "aviso: la exclusividad total la tiene el PID $RANURAS_PID desde hace ${edad} s." >&2
            avisado=1
        fi
        if [ "$edad" -ge "$RANURAS_GLOBAL_RETENCION" ]; then
            echo "aviso: la exclusividad total superó el máximo de ${RANURAS_GLOBAL_RETENCION} s (PID $RANURAS_PID); se libera y la medición debe repetirse." >&2
            ranura_soltar_global
            exit 0
        fi
        sleep 1
    done
}

# ranura_soltar_global — libera la exclusividad total de este proceso y detiene su vigilante.
ranura_soltar_global() {
    if [ -n "${RANURAS_GLOBAL_VIGIA:-}" ]; then
        kill "$RANURAS_GLOBAL_VIGIA" 2>/dev/null || true
    fi
    RANURAS_GLOBAL_VIGIA=""
    local n
    for n in ${RANURAS_GLOBAL_TOMADAS:-}; do
        ranura_soltar_archivo "$(ranura_candado_sin_limite "$n")"
    done
    if [ -n "${RANURAS_GLOBAL_PUERTA:-}" ]; then
        ranura_soltar_archivo "$RANURAS_GLOBAL_PUERTA"
    fi
    RANURAS_GLOBAL_TOMADAS=""
    RANURAS_GLOBAL_PUERTA=""
}

# --- Instancias lanzadas y guardia de empaquetado ---------------------------

# ranura_pids_de_app <app> — PIDs de los procesos que ejecutan el binario de ese
# bundle, salvo este proceso.
ranura_pids_de_app() {
    [ -n "${1:-}" ] || return 0
    # La ruta viaja en el entorno, no en argv: si fuera un argumento, el propio awk
    # aparecería en ps con esa ruta y se contaría como una app viva.
    ps -axo pid=,command= 2>/dev/null | RANURA_BUSCADA="$1/Contents/MacOS/" RANURA_YO="$$" awk '
        index($0, ENVIRON["RANURA_BUSCADA"]) > 0 && $1 != ENVIRON["RANURA_YO"] { print $1 }'
}

# ranura_app_viva <app> — 0 si hay algún proceso ejecutando esa app.
ranura_app_viva() {
    [ -n "$(ranura_pids_de_app "$1")" ]
}

# ranura_registrar_lanzada <pid> — apunta una instancia lanzada por este proceso,
# con la ranura tomada, para que ranura_soltar la cierre al salir.
ranura_registrar_lanzada() {
    if [ -z "${1:-}" ]; then
        echo "error: falta el PID de la instancia." >&2
        return 2
    fi
    if [ -z "${RANURA_CANDADO:-}" ]; then
        echo "error: sin ranura tomada no se puede registrar una instancia." >&2
        return 3
    fi
    # La instancia pertenece al DUEÑO del candado, no al hijo que la lanza: así la
    # cierra el dueño al soltar, aunque la captura la haya lanzado otro proceso.
    _dueno_reg="$(cat "$RANURA_CANDADO.pid" 2>/dev/null || true)"
    if [ -z "$_dueno_reg" ]; then
        echo "error: la ranura no tiene dueño de candado; no se registra la instancia." >&2
        return 3
    fi
    printf '%s %s\n' "$1" "$_dueno_reg" >> "$RANURA_CANDADO.lanzadas"
}

# ranura_de_ruta <ruta> — número de ranura de una app: «Brida Pruebas.app» es la 1 y
# «Brida Pruebas N.app» la N. Vacío si la ruta no es una app de ranura.
ranura_de_ruta() {
    case "$(basename -- "$1")" in
        "Brida Pruebas.app") printf '1' ;;
        "Brida Pruebas "[1-9].app|"Brida Pruebas "1[0-2].app)
            _ranura_nombre="$(basename -- "$1")"
            _ranura_nombre="${_ranura_nombre#Brida Pruebas }"
            printf '%s' "${_ranura_nombre%.app}" ;;
    esac
}

# _ranura_proceso_vivo <pid> — 0 si el proceso existe y no es un zombi.
_ranura_proceso_vivo() {
    local st
    st="$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ')"
    [ -n "$st" ] && [ "${st#Z}" = "$st" ]
}

# ranura_cerrar_registradas <candado> — cierra las instancias que ESTE proceso
# registró y que aún ejecutan la app de la ranura; conserva las de otros dueños.
ranura_cerrar_registradas() {
    local reg otros pid dueno i
    reg="$1.lanzadas"
    [ -f "$reg" ] || return 0
    while read -r pid dueno; do
        [ "$dueno" = "$RANURAS_PID" ] || continue
        if ranura_pids_de_app "$RANURA_APP" | awk -v p="$pid" '$1 == p { f = 1 } END { exit f ? 0 : 1 }'; then
            kill -TERM "$pid" 2>/dev/null || true
            i=0
            while _ranura_proceso_vivo "$pid" && [ "$i" -lt 50 ]; do
                sleep 0.1
                i=$((i + 1))
            done
            if _ranura_proceso_vivo "$pid"; then
                kill -KILL "$pid" 2>/dev/null || true
            fi
        fi
    done < "$reg"
    otros="$(awk -v p="$RANURAS_PID" '$2 != p' "$reg" 2>/dev/null || true)"
    if [ -n "$otros" ]; then
        printf '%s\n' "$otros" > "$reg"
    else
        rm -f "$reg"
    fi
}

# ranura_es_antecesor <pid> — 0 si <pid> es este proceso o uno de sus padres. Así
# un shell que tomó la ranura y lanza empaquetar.sh la vale para ese hijo.
ranura_es_antecesor() {
    local p
    p="$$"
    while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null; do
        [ "$p" = "$1" ] && return 0
        p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')" || p=""
    done
    return 1
}

# ranura_exigir_candado_propio <n> — 0 si este proceso o un antecesor tiene el
# candado de la ranura n. Sin candado, o con el de un proceso ajeno, se niega.
ranura_exigir_candado_propio() {
    local candado dueno
    ranura_exigir "$1" || return 2
    candado="$(ranura_candado "$1")" || return 2
    dueno="$(cat "$candado.pid" 2>/dev/null || true)"
    if [ -z "$dueno" ] || ! _ranura_candado_vivo "$candado"; then
        echo "error: la ranura $1 no tiene candado; tómala con ranura_asignar antes de escribir en ella." >&2
        return 3
    fi
    if ! ranura_es_antecesor "$dueno"; then
        echo "error: la ranura $1 la tiene el PID $dueno, que no es este proceso ni uno de sus padres; no se escribe en una ranura ajena." >&2
        return 3
    fi
    return 0
}

# ranura_guardia_empaquetado <n> <app> — niega escribir en la ranura si el
# candado no es propio o si su app la está ejecutando otro proceso.
ranura_guardia_empaquetado() {
    local pids
    ranura_exigir_candado_propio "$1" || return 3
    pids="$(ranura_pids_de_app "$2" | tr '\n' ' ')"
    if [ -n "$pids" ]; then
        echo "error: la app de la ranura $1 se está ejecutando (PID ${pids% }); ciérrala antes de empaquetar." >&2
        return 3
    fi
    return 0
}

# --- Diagnóstico ------------------------------------------------------------

# ranura_estado — quién tiene cada ranura, con su PID, su antigüedad y si su app vive.
ranura_estado() {
    local total i candado app pid estado edad viva
    total="$(ranura_total)" || return 2
    printf 'ranura\tbundle\tapp\tcandado\testado\tpid\tantigüedad\tapp_viva\n'
    i=1
    while [ "$i" -le "$total" ]; do
        candado="$(ranura_candado "$i")"
        app="$(ranura_app "$i")"
        pid=""
        estado="libre"
        edad="—"
        if [ -f "$candado.pid" ]; then
            pid="$(cat "$candado.pid" 2>/dev/null || true)"
            if [ -n "$pid" ] && _ranura_candado_vivo "$candado"; then
                estado="ocupada"
                edad="$(ps -o etime= -p "$pid" 2>/dev/null | tr -d ' ')"
            else
                estado="libre (PID obsoleto ${pid:-?})"
                pid=""
            fi
        fi
        viva="no"
        if ranura_app_viva "$app"; then
            viva="sí"
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$i" "$(ranura_bundle "$i")" "$app" \
            "$candado" "$estado" "${pid:-—}" "${edad:-—}" "$viva"
        i=$((i + 1))
    done
}

# --- Prueba en seco ---------------------------------------------------------

# ranura_autocomprobacion — usa un volumen temporal y procesos hijos: comprueba
# la asignación, que dos ranuras no comparten candado y que la tercera no puede
# tomar una ocupada. No lanza la app ni envía eventos.
ranura_autocomprobacion() (
    # Hermética: no hereda RANURA, candados, guardias ni dueños del shell que la lanza.
    unset RANURA RANURA_BUNDLE RANURA_APP RANURA_CANDADO RANURA_ALMACEN \
          RANURA_DESPLAZAMIENTO RANURA_TOMADA OMITIR_CANDADO CANDADO APP APP_FINAL \
          GUARDIA_BUNDLE_ESPERADO GUARDIA_APP_ESPERADA BRIDA_BUNDLE_ESPERADO
    RANURAS_PID="$$"
    RANURAS_BUNDLE1="$RANURAS_BASE_ID"
    mkdir -p "$BRIDA_TMP" || return 1
    _base="$(mktemp -d "$BRIDA_TMP/ranuras-seco.XXXXXX")" || return 1
    # Los hijos de la prueba heredan estos valores: nunca tocan los dirs reales.
    BRIDA_BUILDS="$_base"
    BRIDA_TMP="$_base/tmp"
    export BRIDA_BUILDS BRIDA_TMP
    _aqui="$_RANURAS_LIB_DIR"
    trap 'rm -rf "$_base"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _fallos=0
    _comprobar() {
        if [ "$2" = "$3" ]; then
            printf '  OK  %s\n' "$1"
        else
            printf '  FALLO  %s (esperado «%s», obtenido «%s»)\n' "$1" "$3" "$2"
            _fallos=$((_fallos + 1))
        fi
    }

    # Aislamiento de identidad con el volumen simulado.
    RANURAS_VOLUMEN="$_base"
    RANURAS_APPS="$_base/apps"
    RANURAS_APP1="$_base/apps/Brida Pruebas.app"
    RANURAS=3
    export RANURAS_VOLUMEN RANURAS_APPS RANURAS_APP1 RANURAS

    # El tipo de sistema de archivos es inyectable: un montaje de red no vale,
    # aunque la ruta esté dentro del árbol de builds; uno local sí.
    if RANURAS_TIPO_FS_PRUEBA=smbfs ranura_volumen_listo >/dev/null 2>"$_base/red.err"; then
        echo '  FALLO  un almacén en smbfs debe rechazarse'
        _fallos=$((_fallos + 1))
    elif /usr/bin/grep -q 'sistema de archivos no local («smbfs»)' "$_base/red.err"; then
        echo '  OK  rechaza smbfs con causa y tipo'
    else
        echo '  FALLO  el rechazo de smbfs no nombra el tipo'
        _fallos=$((_fallos + 1))
    fi
    if RANURAS_TIPO_FS_PRUEBA=apfs ranura_volumen_listo >/dev/null 2>&1; then
        echo '  OK  acepta un sistema de archivos local (apfs)'
    else
        echo '  FALLO  rechaza un sistema de archivos local (apfs)'
        _fallos=$((_fallos + 1))
    fi

    echo "Ranuras: identidad y aislamiento"
    _comprobar "bundle de la ranura 2" "$(ranura_bundle 2)" "$RANURAS_BASE_ID.2"
    _comprobar "bundle de la ranura 3" "$(ranura_bundle 3)" "$RANURAS_BASE_ID.3"
    _comprobar "app de la ranura 2" "$(ranura_app 2)" "$_base/apps/Brida Pruebas 2.app"
    _comprobar "candado de la ranura 1 (antiguo)" "$(ranura_candado 1)" "$_base/capturas.lock"
    _comprobar "candado de la ranura 2" "$(ranura_candado 2)" "$_base/capturas-2.lock"
    if [ "$(ranura_candado 1)" = "$(ranura_candado 2)" ]; then
        echo '  FALLO  las ranuras 1 y 2 comparten candado'
        _fallos=$((_fallos + 1))
    else
        echo '  OK  las ranuras 1 y 2 no comparten candado'
    fi
    if [ "$(ranura_almacen 1)" = "$(ranura_almacen 2)" ]; then
        echo '  FALLO  las ranuras 1 y 2 comparten almacén'
        _fallos=$((_fallos + 1))
    else
        echo '  OK  las ranuras 1 y 2 no comparten almacén'
    fi
    _comprobar "desplazamiento de la ranura 3" "$(ranura_desplazamiento 3)" "48"

    # Una ranura con app empaquetada se prefiere a otra libre pero vacía.
    mkdir -p "$RANURAS_APPS/Brida Pruebas 3.app"
    _comprobar "prefiere la ranura con app" "$(ranura_elegir_libre)" "3"
    rm -rf "$RANURAS_APPS/Brida Pruebas 3.app"

    # Hijo que toma una ranura, la anuncia y la conserva hasta que lo paramos.
    cat > "$_base/hijo.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_asignar 30 || exit 3
printf '%s\n' "\$RANURA"
: > "$_base/listo.\$RANURA"
while [ ! -f "$_base/parar" ]; do sleep 0.1; done
ranura_soltar
FIN
    chmod 755 "$_base/hijo.sh"

    echo "Ranuras: asignación sin pisarse"
    _hijos=""
    _i=1
    while [ "$_i" -le 3 ]; do
        "$_base/hijo.sh" > "$_base/salida.$_i" 2>"$_base/error.$_i" &
        _hijos="$_hijos $!"
        _i=$((_i + 1))
    done
    _esperas=0
    while [ ! -f "$_base/listo.1" ] || [ ! -f "$_base/listo.2" ] || [ ! -f "$_base/listo.3" ]; do
        if [ "$_esperas" -ge 50 ]; then
            echo '  FALLO  los hijos no tomaron ranura a tiempo'
            _fallos=$((_fallos + 1))
            break
        fi
        _esperas=$((_esperas + 1))
        sleep 0.1
    done
    _r1="$(cat "$_base/salida.1" 2>/dev/null)"
    _r2="$(cat "$_base/salida.2" 2>/dev/null)"
    _r3="$(cat "$_base/salida.3" 2>/dev/null)"
    if [ "$(printf '%s\n%s\n%s\n' "$_r1" "$_r2" "$_r3" | sort -u | wc -l | tr -d ' ')" = "3" ]; then
        echo "  OK  tres procesos tomaron ranuras distintas ($_r1, $_r2 y $_r3)"
    else
        echo "  FALLO  dos procesos compartieron ranura («$_r1», «$_r2», «$_r3»)"
        _fallos=$((_fallos + 1))
    fi
    if "$_aqui/ranuras.sh" asignar 1 >/dev/null 2>&1; then
        echo '  FALLO  se asignó una ranura con 1, 2 y 3 ocupadas'
        _fallos=$((_fallos + 1))
    else
        echo '  OK  sin ranura libre la asignación falla'
    fi
    : > "$_base/parar"
    for _h in $_hijos; do wait "$_h" 2>/dev/null || true; done
    if [ -f "$_base/capturas.lock.pid" ] && [ -f "$_base/capturas-2.lock.pid" ]; then
        echo '  FALLO  quedaron candados tras cerrar los hijos'
        _fallos=$((_fallos + 1))
    else
        echo '  OK  los candados se liberan al salir'
    fi

    # La exclusividad total toma la puerta y todas las ranuras: mientras dura,
    # ninguna asignación nueva puede empezar.
    echo "Ranuras: exclusividad total"
    cat > "$_base/global.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_tomar_global 10 || exit 3
: > "$_base/global.tomada"
while [ ! -f "$_base/parar-global" ]; do sleep 0.1; done
ranura_soltar_global
FIN
    chmod 755 "$_base/global.sh"
    "$_base/global.sh" > /dev/null 2>&1 &
    _hg=$!
    _esperas=0
    while [ ! -f "$_base/global.tomada" ]; do
        if [ "$_esperas" -ge 50 ]; then break; fi
        _esperas=$((_esperas + 1)); sleep 0.1
    done
    if [ -f "$_base/global.tomada" ] && [ -f "$_base/capturas.lock.pid" ] \
       && [ -f "$_base/capturas-2.lock.pid" ] && [ -f "$_base/capturas-3.lock.pid" ]; then
        echo '  OK  la medición retiene la puerta y las tres ranuras'
    else
        echo '  FALLO  la medición no retuvo todas las ranuras'
        _fallos=$((_fallos + 1))
    fi
    if "$_aqui/ranuras.sh" asignar 1 >/dev/null 2>&1; then
        echo '  FALLO  se asignó ranura durante la exclusividad total'
        _fallos=$((_fallos + 1))
    else
        echo '  OK  durante la medición no se asigna ninguna ranura'
    fi
    : > "$_base/parar-global"
    wait "$_hg" 2>/dev/null || true
    if [ -f "$_base/capturas-puerta.lock.pid" ]; then
        echo '  FALLO  la puerta quedó tomada tras la medición'
        _fallos=$((_fallos + 1))
    else
        echo '  OK  la puerta se libera al terminar'
    fi

    # --- Exclusividad todo o nada, retención máxima y estado ------------
    _probar() {
        _texto="$1"
        shift
        if "$@"; then
            printf '  OK  %s\n' "$_texto"
        else
            printf '  FALLO  %s\n' "$_texto"
            _fallos=$((_fallos + 1))
        fi
    }
    # Fábrica de una app falsa de pruebas: un proceso «sh» con la ruta del bundle.
    _app_falsa() {
        mkdir -p "$1/Contents/MacOS"
        cat > "$1/Contents/MacOS/Brida" <<'FIN'
#!/bin/sh
trap 'exit 0' TERM
while :; do sleep 0.2; done
FIN
        chmod 755 "$1/Contents/MacOS/Brida"
    }
    _app_falsa "$RANURAS_APPS/Brida Pruebas 2.app"
    _app_falsa "$RANURAS_APPS/Brida Pruebas 3.app"

    echo "Ranuras: exclusividad todo o nada (L21)"
    # El dueño de la ranura 2 lanza su instancia y la registra.
    cat > "$_base/dueno2.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_tomar 2 || exit 3
"\$RANURA_APP/Contents/MacOS/Brida" >/dev/null 2>&1 &
echo "\$!" > "$_base/dueno2.instancia"
ranura_registrar_lanzada "\$!" || exit 3
: > "$_base/dueno2.listo"
while [ ! -f "$_base/dueno2.parar" ]; do sleep 0.1; done
ranura_soltar
FIN
    cat > "$_base/todo.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
if ranura_tomar_global "\$1"; then
    : > "$_base/todo.tomada"
    while [ ! -f "$_base/todo.parar" ]; do sleep 0.1; done
    ranura_soltar_global
    exit 0
fi
: > "$_base/todo.fallo"
exit 3
FIN
    cat > "$_base/largo.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
RANURAS_GLOBAL_AVISO=1
RANURAS_GLOBAL_RETENCION=3
export RANURAS_GLOBAL_AVISO RANURAS_GLOBAL_RETENCION
ranura_tomar_global 10 || exit 3
: > "$_base/largo.tomada"
while [ ! -f "$_base/largo.parar" ]; do sleep 0.1; done
ranura_soltar_global
FIN
    chmod 755 "$_base/dueno2.sh" "$_base/todo.sh" "$_base/largo.sh"

    "$_base/dueno2.sh" > /dev/null 2>&1 &
    _d2=$!
    _esperas=0
    while [ ! -f "$_base/dueno2.listo" ] && [ "$_esperas" -lt 50 ]; do
        _esperas=$((_esperas + 1)); sleep 0.1
    done
    _probar "el dueño de la ranura 2 queda listo con su instancia" [ -f "$_base/dueno2.listo" ]

    # La global espera a la ranura 2 durante 12 s. Mientras espera no debe
    # retener ninguna otra ranura ni la puerta: un tercero debe poder tomar la 1.
    "$_base/todo.sh" 12 > /dev/null 2>"$_base/todo.err" &
    _tg=$!
    sleep 1
    _probar "mientras espera, la global no retiene la ranura 1" \
        sh -c ". \"$_aqui/ranuras.sh\"; ranura_tomar_candado_archivo \"\$(ranura_candado 1)\" 50 0.1 && ranura_soltar_archivo \"\$(ranura_candado 1)\""
    _probar "mientras espera, la global retiene la puerta: una asignación nueva espera (equidad)" \
        sh -c "unset RANURA; . \"$_aqui/ranuras.sh\"; ! ranura_asignar 2"
    wait "$_tg"
    _probar "la global agota su plazo y falla sin retener nada" \
        sh -c "[ -f \"$_base/todo.fallo\" ] && [ ! -f \"$_base/capturas.lock.pid\" ] && [ ! -f \"$_base/capturas-3.lock.pid\" ] && [ ! -f \"$_base/capturas-puerta.lock.pid\" ]"

    # Estado: quién tiene cada ranura, su PID, su antigüedad y si la app vive.
    _linea2="$(sh -c ". \"$_aqui/ranuras.sh\"; ranura_estado" 2>/dev/null | awk -F'\t' '$1 == 2')"
    _linea1="$(sh -c ". \"$_aqui/ranuras.sh\"; ranura_estado" 2>/dev/null | awk -F'\t' '$1 == 1')"
    _probar "estado: la ranura 2 muestra el PID del dueño" \
        sh -c "printf '%s' \"$_linea2\" | awk -F'\t' '\$6 == $_d2 { ok = 1 } END { exit ok ? 0 : 1 }'"
    _probar "estado: la ranura 2 indica que su app está viva" \
        sh -c "printf '%s' \"$_linea2\" | awk -F'\t' '\$8 == \"sí\" { ok = 1 } END { exit ok ? 0 : 1 }'"
    _probar "estado: la ranura 1 aparece libre" \
        sh -c "printf '%s' \"$_linea1\" | awk -F'\t' '\$5 == \"libre\" { ok = 1 } END { exit ok ? 0 : 1 }'"

    # Candado propio para empaquetar. Sin candado, o con el de otro, se niega.
    _probar "sin candado, empaquetar se niega a escribir en la ranura 3" \
        sh -c ". \"$_aqui/ranuras.sh\"; ! ranura_exigir_candado_propio 3 2>/dev/null"
    _probar "con el candado de otro proceso, empaquetar se niega y nombra su PID" \
        sh -c ". \"$_aqui/ranuras.sh\"; ! ranura_exigir_candado_propio 2 2>\"$_base/g2.err\" && grep -q \"$_d2\" \"$_base/g2.err\""

    # Se niega si la app de la ranura está viva aunque el candado sea propio.
    ranura_tomar 3 || echo '  FALLO  no se pudo tomar la ranura 3 para la prueba de guardia'
    _probar "con candado propio de un antecesor, empaquetar sigue" \
        sh -c ". \"$_aqui/ranuras.sh\"; ranura_exigir_candado_propio 3"
    "$RANURAS_APPS/Brida Pruebas 3.app/Contents/MacOS/Brida" >/dev/null 2>&1 &
    _viva3=$!
    _probar "con la app de la ranura viva, empaquetar se niega" \
        sh -c "! . \"$_aqui/ranuras.sh\"; ! ranura_guardia_empaquetado 3 \"$RANURAS_APPS/Brida Pruebas 3.app\" 2>/dev/null"
    kill "$_viva3" 2>/dev/null
    wait "$_viva3" 2>/dev/null
    rm -rf "$RANURAS_APPS/Brida Pruebas 3.app"
    _app_falsa "$RANURAS_APPS/Brida Pruebas 3.app"
    _probar "sin app viva, la guardia acepta la ranura propia" \
        sh -c ". \"$_aqui/ranuras.sh\"; ranura_guardia_empaquetado 3 \"$RANURAS_APPS/Brida Pruebas 3.app\" 2>/dev/null"
    rm -rf "$RANURAS_APPS/Brida Pruebas 3.app"
    ranura_soltar

    # Empaquetar real, sin candado: sale con 3 antes de tocar nada.
    _emp_tmp="$_base/tmp-emp"
    mkdir -p "$_emp_tmp"
    perl -e 'alarm 60; exec @ARGV' env HOME="$_base/casa" RANURA=3 APP="$_base/apps/Brida Pruebas 3.app" \
        BRIDA_BUILDS="$_base" BRIDA_TMP="$_emp_tmp" RANURAS_VOLUMEN="$_base" \
        RANURAS_APPS="$_base/apps" sh "$_aqui/../empaquetar.sh" >/dev/null 2>"$_base/emp.err"
    _erc=$?
    _probar "empaquetar sin candado sale con 3" [ "$_erc" = 3 ]
    _probar "empaquetar sin candado no crea la app de la ranura" [ ! -e "$_base/apps/Brida Pruebas 3.app" ]
    _probar "empaquetar sin candado no crea temporales" \
        sh -c "[ \$(find \"$_emp_tmp\" -name 'empaquetar.*' | wc -l) -eq 0 ]"

    # Soltar: cierra solo las instancias que este proceso registró.
    _inst2="$(cat "$_base/dueno2.instancia" 2>/dev/null)"
    "$RANURAS_APPS/Brida Pruebas 2.app/Contents/MacOS/Brida" >/dev/null 2>&1 &
    _ajena=$!
    : > "$_base/dueno2.parar"
    wait "$_d2"
    _probar "soltar cierra la instancia registrada por el dueño" \
        sh -c "! kill -0 \"$_inst2\" 2>/dev/null"
    _probar "soltar no toca una instancia que no registró este proceso" \
        sh -c "kill -0 \"$_ajena\" 2>/dev/null"
    kill "$_ajena" 2>/dev/null

    # Retención máxima: pasado el plazo, la global se libera con aviso.
    "$_base/largo.sh" > /dev/null 2>"$_base/largo.err" &
    _lg=$!
    _esperas=0
    while [ ! -f "$_base/largo.tomada" ] && [ "$_esperas" -lt 50 ]; do
        _esperas=$((_esperas + 1)); sleep 0.1
    done
    sleep 5
    _probar "retención máxima: la global libera los candados al pasar el plazo" \
        sh -c "[ \$(find \"$_base\" -name 'capturas*.lock.pid' | wc -l) -eq 0 ]"
    _probar "retención máxima: avisa de la retención y del PID que la tiene" \
        sh -c "grep -q 'máximo' \"$_base/largo.err\" && grep -q \"$_lg\" \"$_base/largo.err\""
    : > "$_base/largo.parar"
    wait "$_lg"

    # La guardia rechaza el bundle de otra ranura.
    if [ -f "$_aqui/guardia-ui.sh" ]; then
        echo "Ranuras: guardia"
        ( . "$_aqui/guardia-ui.sh"
          unset GUARDIA_BUNDLE_ESPERADO GUARDIA_APP_ESPERADA
          if guardia_bundle_aceptado "$RANURAS_BASE_ID.2" "$RANURAS_BASE_ID"; then exit 1; fi
          if ! guardia_bundle_aceptado "$RANURAS_BASE_ID.2" "$RANURAS_BASE_ID.2"; then exit 1; fi
          if ! guardia_bundle_aceptado "$RANURAS_BASE_ID" ""; then exit 1; fi
          exit 0 ) >/dev/null 2>&1
        if [ $? -eq 0 ]; then
            echo '  OK  la guardia exige el bundle de la ranura propia'
        else
            echo '  FALLO  la guardia aceptó o rechazó el bundle equivocado'
            _fallos=$((_fallos + 1))
        fi
    fi

    # --- RANURA heredada, PID reutilizado, registro, puerta, bypass
    echo "Ranuras: comprobaciones de la ranura heredada"
    _con_limite() {
        _seg="$1"
        shift
        perl -e 'alarm shift; exec @ARGV' "$_seg" "$@"
    }
    _esperar_archivo() {
        _ev=0
        while [ ! -f "$1" ] && [ "$_ev" -lt 100 ]; do
            _ev=$((_ev + 1))
            sleep 0.1
        done
        [ -f "$1" ]
    }
    _contiene() {
        printf '%s' "$1" | grep -q "$2"
    }
    _vacio() {
        [ -z "$(ls -A "$1" 2>/dev/null)" ]
    }
    _guardia_antes_de_mv() {
        awk '
            /ranura_guardia_empaquetado/ { g = NR }
            /mv "\$APP_FINAL" "\$APP_REEMPLAZO_BACKUP"|mv "\$APP" "\$APP_FINAL"/ {
                n++
                if (g == 0 || NR - g > 6) bad = 1
            }
            END { exit (bad || n < 2) ? 1 : 0 }
        ' "$1"
    }

    # (a) RANURA heredada de un antecesor: el hijo la acepta sin esperar su candado.
    cat > "$_base/hijo-heredado.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_asignar 3 && printf '%s' "\$RANURA"
FIN
    cat > "$_base/dueno-heredado.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_tomar 2 || exit 3
sh "$_base/hijo-heredado.sh" > "$_base/heredado.salida" 2>&1
echo "\$?" > "$_base/heredado.rc"
: > "$_base/heredado.listo"
while [ ! -f "$_base/heredado.parar" ]; do sleep 0.1; done
ranura_soltar
FIN
    chmod 755 "$_base/hijo-heredado.sh" "$_base/dueno-heredado.sh"
    _con_limite 60 "$_base/dueno-heredado.sh" >/dev/null 2>&1 &
    _dh=$!
    _esperar_archivo "$_base/heredado.listo"
    _hs="$(cat "$_base/heredado.salida" 2>/dev/null)"
    _hr="$(cat "$_base/heredado.rc" 2>/dev/null)"
    _probar "RANURA heredada de un antecesor: el hijo la acepta sin esperar" \
        sh -c '[ "$1" = 2 ] && [ "$2" = 0 ]' _ "$_hs" "$_hr"
    : > "$_base/heredado.parar"
    wait "$_dh" 2>/dev/null || true

    # (b) RANURA heredada de un dueño que NO es antecesor: no se acepta.
    cat > "$_base/dueno-ajeno.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_tomar 2 || exit 3
: > "$_base/ajeno.listo"
while [ ! -f "$_base/ajeno.parar" ]; do sleep 0.1; done
ranura_soltar
FIN
    cat > "$_base/hijo-ajeno.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_asignar 2
FIN
    chmod 755 "$_base/dueno-ajeno.sh" "$_base/hijo-ajeno.sh"
    _con_limite 60 "$_base/dueno-ajeno.sh" >/dev/null 2>&1 &
    _da=$!
    _esperar_archivo "$_base/ajeno.listo"
    RANURA=2 _con_limite 30 sh "$_base/hijo-ajeno.sh" >/dev/null 2>&1
    _ajeno_rc=$?
    _probar "RANURA heredada de un dueño que no es antecesor no se acepta" [ "$_ajeno_rc" != 0 ]
    : > "$_base/ajeno.parar"
    wait "$_da" 2>/dev/null || true

    # (c) Candado con PID vivo pero otra hora de inicio: obsoleto (PID reutilizado).
    sleep 60 &
    _vivo=$!
    _c3="$RANURAS_VOLUMEN/capturas-3.lock"
    printf '%s\n' "$_vivo" > "$_c3.pid"
    printf '%s\n' "Mon Jan  1 00:00:00 2001" > "$_c3.inicio"
    _con_limite 20 sh -c ". \"$_aqui/ranuras.sh\"; _ranura_candado_vivo \"$_c3\""
    _rv=$?
    _probar "un candado con PID vivo y otra hora de inicio se considera obsoleto" [ "$_rv" = 1 ]
    _est3="$(_con_limite 20 sh -c ". \"$_aqui/ranuras.sh\"; ranura_estado" 2>/dev/null | awk -F'\t' '$1 == 3')"
    _probar "ranura_estado muestra obsoleto el candado con PID reutilizado" _contiene "$_est3" obsoleto
    _con_limite 20 sh -c ". \"$_aqui/ranuras.sh\"; RANURAS_TIMEOUT=2; ranura_tomar 3 2 && ranura_soltar"
    _rtp=$?
    _probar "ranura_tomar toma una ranura cuyo candado tiene PID reutilizado" [ "$_rtp" = 0 ]
    printf '%s\n' "$_vivo" > "$_c3.pid"
    _ini="$(_ranura_inicio_proceso "$_vivo" 2>/dev/null)"
    printf '%s\n' "$_ini" > "$_c3.inicio"
    _con_limite 20 sh -c ". \"$_aqui/ranuras.sh\"; RANURAS_TIMEOUT=1; ranura_tomar 3 1"
    _rvt=$?
    _probar "un candado vivo con su misma hora de inicio no se toma" [ "$_rvt" != 0 ]
    kill "$_vivo" 2>/dev/null
    wait "$_vivo" 2>/dev/null || true
    rm -f "$_c3.pid" "$_c3.inicio"

    # (d) Instancia registrada desde un hijo: se asocia al dueño del candado.
    cat > "$_base/dueno-registro.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_tomar 2 || exit 3
echo "\$\$" > "$_base/registro.dueno"
sh -c '. "$_aqui/ranuras.sh"; ranura_registrar_lanzada 4242' || exit 3
: > "$_base/registro.listo"
while [ ! -f "$_base/registro.parar" ]; do sleep 0.1; done
ranura_soltar
FIN
    chmod 755 "$_base/dueno-registro.sh"
    _con_limite 60 "$_base/dueno-registro.sh" >/dev/null 2>&1 &
    _dr=$!
    _esperar_archivo "$_base/registro.listo"
    _dn="$(cat "$_base/registro.dueno" 2>/dev/null)"
    _probar "una instancia registrada desde un hijo queda asociada al dueño del candado" \
        grep -qx "4242 $_dn" "$_base/capturas-2.lock.lanzadas"
    : > "$_base/registro.parar"
    wait "$_dr" 2>/dev/null || true

    # (e) Con la puerta retenida por una global, ranura_tomar espera y no entra.
    cat > "$_base/puerta-retenida.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
/usr/bin/shlock -f "\$(ranura_puerta).pid" -p "\$\$" || exit 3
: > "$_base/puerta.tomada"
sleep 6
rm -f "\$(ranura_puerta).pid"
FIN
    chmod 755 "$_base/puerta-retenida.sh"
    _con_limite 30 "$_base/puerta-retenida.sh" >/dev/null 2>&1 &
    _pr=$!
    _esperar_archivo "$_base/puerta.tomada"
    _con_limite 20 sh -c ". \"$_aqui/ranuras.sh\"; RANURAS_TIMEOUT=2; ranura_tomar 1 2 && ranura_soltar" >/dev/null 2>&1
    _rpt=$?
    _probar "con la puerta retenida, ranura_tomar espera y no entra" [ "$_rpt" != 0 ]
    wait "$_pr" 2>/dev/null || true

    # (f) BYPASS 1: BUNDLE_ID de producción con APP de la ranura 2, sin su candado.
    _bp="$_base/bypass"
    mkdir -p "$_bp/Brida Pruebas 2.app" "$_emp_tmp"
    _emp() {
        env -u RANURA -u OMITIR_CANDADO -u RANURA_CANDADO \
            BRIDA_BUILDS="$_base" BRIDA_TMP="$_emp_tmp" \
            RANURAS_VOLUMEN="$_base" RANURAS_APPS="$_base/apps" "$@"
    }
    _emp HOME="$_base/casa" BUNDLE_ID="$BRIDA_IDENTIFICADOR" APP="$_bp/Brida Pruebas 2.app" \
        perl -e 'alarm 60; exec @ARGV' sh "$_aqui/../empaquetar.sh" >/dev/null 2>"$_base/bp1.err"
    _bp1=$?
    _probar "BUNDLE_ID de producción no esquiva el candado de la ranura 2" [ "$_bp1" != 0 ]
    _probar "BUNDLE_ID de producción no escribe en la app de la ranura 2" _vacio "$_bp/Brida Pruebas 2.app"

    # (g) BYPASS 2: RANURA=1 con el candado 1 propio, pero APP de la ranura 2.
    cat > "$_base/bypass-2.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_tomar 1 || exit 3
HOME="$_base/casa" RANURA=1 BRIDA_BUILDS="$_base" BRIDA_TMP="$_emp_tmp" RANURAS_VOLUMEN="$_base" RANURAS_APPS="$_base/apps" APP="$_bp/Brida Pruebas 2.app" sh "$_aqui/../empaquetar.sh" >/dev/null 2>"$_base/bp2.err"
echo "\$?" > "$_base/bp2.rc"
ranura_soltar
FIN
    chmod 755 "$_base/bypass-2.sh"
    _con_limite 60 "$_base/bypass-2.sh" >/dev/null 2>&1
    _bp2="$(cat "$_base/bp2.rc" 2>/dev/null)"
    _probar "RANURA=1 no escribe en la app de la ranura 2 aunque tenga su propio candado" \
        sh -c '[ -n "$1" ] && [ "$1" != 0 ]' _ "$_bp2"
    _probar "la app de la ranura 2 queda intacta tras el intento con RANURA=1" _vacio "$_bp/Brida Pruebas 2.app"

    # (h) La guardia de empaquetar.sh se repite justo antes de cada mv que escribe la app.
    _probar "empaquetar repite la guardia justo antes de cada mv de la app de ranura" \
        _guardia_antes_de_mv "$_aqui/../empaquetar.sh"

    # (i) capturar.sh real, hijo del dueño de la ranura 2: acepta la ranura sin esperar.
    rm -rf "$RANURAS_APPS/Brida Pruebas 2.app"
    cat > "$_base/dueno-captura.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_tomar 2 || exit 3
env -u APP RANURAS_TIMEOUT=3 sh "$_aqui/../capturas/brida/capturar.sh" > "$_base/captura-hijo.out" 2>&1
echo "\$?" > "$_base/captura-hijo.rc"
ranura_soltar
FIN
    chmod 755 "$_base/dueno-captura.sh"
    _con_limite 60 "$_base/dueno-captura.sh" >/dev/null 2>&1
    _cap_rc="$(cat "$_base/captura-hijo.rc" 2>/dev/null)"
    _probar "capturar.sh hijo del dueño de la ranura 2 acepta la ranura sin esperar" \
        sh -c '[ "$1" = 2 ] && grep -q "falta la app de la ranura 2" "$2"' _ "$_cap_rc" "$_base/captura-hijo.out"

    # (j) capturar.sh con APP de ranura y sin RANURA: toma el candado de esa ranura.
    cat > "$_base/retenedor.sh" <<FIN
#!/bin/sh
. "$_aqui/ranuras.sh"
ranura_tomar "\$1" 5 || exit 3
: > "$_base/retenedor-\$1.listo"
while [ ! -f "$_base/retenedor-\$1.parar" ]; do sleep 0.1; done
ranura_soltar
FIN
    chmod 755 "$_base/retenedor.sh"
    _con_limite 60 "$_base/retenedor.sh" 2 >/dev/null 2>&1 &
    _rt2=$!
    _esperar_archivo "$_base/retenedor-2.listo"
    env -u RANURA -u RANURA_CANDADO -u OMITIR_CANDADO RANURAS_TIMEOUT=2 APP="$RANURAS_APPS/Brida Pruebas 2.app" \
        perl -e 'alarm 60; exec @ARGV' sh "$_aqui/../capturas/brida/capturar.sh" >"$_base/legado.out" 2>&1
    _lrc=$?
    _probar "ruta heredada: espera el candado de la ranura de su APP" [ "$_lrc" = 3 ]
    _probar "ruta heredada: avisa de la espera" grep -q "Esperando la ranura" "$_base/legado.out"
    : > "$_base/retenedor-2.parar"
    wait "$_rt2" 2>/dev/null || true

    # (k) capturar.sh con APP de ranura sin RANURA: libera su candado al salir.
    env -u RANURA -u RANURA_CANDADO -u OMITIR_CANDADO RANURAS_TIMEOUT=2 APP="$RANURAS_APPS/Brida Pruebas.app" \
        perl -e 'alarm 60; exec @ARGV' sh "$_aqui/../capturas/brida/capturar.sh" >/dev/null 2>&1
    _probar "ruta heredada libera su candado al salir" [ ! -e "$_base/capturas.lock.pid" ]

    if [ "$_fallos" -eq 0 ]; then
        echo "autocomprobación de ranuras: OK (sin lanzar apps ni enviar eventos)"
        return 0
    fi
    echo "autocomprobación de ranuras: $_fallos FALLOS" >&2
    return 1
)

# Solo actúa si se ejecuta directamente; al cargarse con `.` no hace nada.
case "$(basename -- "$0")" in
    ranuras.sh)
        case "${1:-}" in
            autocomprobacion|--autocomprobacion) ranura_autocomprobacion ;;
            estado|--estado) ranura_estado ;;
            asignar)
                # Imprime la ranura asignada y la libera al salir (diagnóstico).
                trap 'ranura_soltar' EXIT HUP INT TERM
                ranura_asignar "${2:-$RANURAS_TIMEOUT}" || exit 3
                printf '%s\n' "$RANURA" ;;
            elegir) ranura_elegir_libre ;;
            '')
                echo "uso: ranuras.sh autocomprobacion | estado | elegir | asignar [segundos]" >&2
                exit 2 ;;
            *)
                echo "orden desconocida: $1 (autocomprobacion estado elegir asignar)" >&2
                exit 2 ;;
        esac ;;
esac
