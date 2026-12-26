#!/bin/bash
# probar-instalar.sh — pruebas de scripts/instalar.sh contra un destino temporal.
#
# No toca ~/Applications ni la Brida del usuario: crea bundles de prueba
# firmados ad-hoc, con un ejecutable que simula la autocomprobación, y comprueba
# instalación, respaldo, vuelta atrás automática, rechazo de firmas y bloqueo
# mientras la app está abierta. También valida la política de firma del bundle
# de pruebas sin compilar. Uso: scripts/probar-instalar.sh
#
# Ningún caso llega a un llavero del usuario, tampoco con su HOME real: la batería
# se ejecuta confinada, con HOME propio, y los casos con certificado usan un
# llavero temporal que se borra al salir. Los casos que exigen un certificado de
# equipo emitido por Apple se omiten salvo petición explícita con
# BRIDA_PRUEBA_LLAVERO_EQUIPO=<ruta del llavero>; en ese caso macOS puede preguntar.
set -u

RAIZ="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)"
BRIDA_PROJECT_ROOT="${BRIDA_PROJECT_ROOT:-$(CDPATH= cd -- "$RAIZ/.." && pwd -P)}"
. "$RAIZ/scripts/llavero-prueba.sh"
LLAVERO_EQUIPO="${BRIDA_PRUEBA_LLAVERO_EQUIPO:-}"
[ -n "$LLAVERO_EQUIPO" ] || llavero_prueba_confinar "$0" "$@"
. "$RAIZ/scripts/rutas-brida.sh"
INSTALADOR="$RAIZ/scripts/instalar.sh"
EMPAQUETADOR="$RAIZ/empaquetar.sh"
[ -x "$INSTALADOR" ] || { echo "falta $INSTALADOR" >&2; exit 2; }
[ -x "$EMPAQUETADOR" ] || { echo "falta $EMPAQUETADOR" >&2; exit 2; }
bash -n "$INSTALADOR" || { echo "instalar.sh con error de sintaxis" >&2; exit 2; }
bash -n "$EMPAQUETADOR" || { echo "empaquetar.sh con error de sintaxis" >&2; exit 2; }

# Toda la batería y sus procesos hijos trabajan con el almacén aislado.
export BRIDA_ALMACEN_AISLADO=1

mkdir -p "$BRIDA_TMP" || { echo "no se pudo preparar BRIDA_TMP=$BRIDA_TMP" >&2; exit 2; }
TMPDIR="$BRIDA_TMP"
export TMPDIR
TMP="$(/usr/bin/mktemp -d "$BRIDA_TMP/probar-instalar.XXXXXX")"
TMP="$(CDPATH= cd -- "$TMP" && pwd -P)"
STUB="$TMP/simulador"
CASOS="$TMP/casos"
PID_ABIERTO=""
FALLOS=0

limpiar() {
    [ -z "$PID_ABIERTO" ] || kill -KILL "$PID_ABIERTO" 2>/dev/null || true
    llavero_prueba_borrar || true
    /bin/rm -rf "$TMP"
}
trap limpiar EXIT INT TERM

llavero_prueba_aislar_casa "$TMP/casa" || { echo "no se pudo aislar HOME" >&2; exit 2; }

ok() { echo "OK    $*"; }
ko() { echo "FALLO $*" >&2; FALLOS=$((FALLOS + 1)); }

# Registro de cada lectura del llavero que hace el simulador (una ruta por línea):
# permite comprobar desde qué ruta se ejecutó el preflight.
REGISTRO_LLAVERO="$TMP/registro-llavero.txt"
# Testigo universal: cualquier ejecución del binario de una fixture deja aquí su
# argumento. Las pruebas de firma lo vacían antes de cada caso y comprueban que
# sigue vacío: es la prueba de que el candidato rechazado no se ejecutó.
TESTIGO="$TMP/testigo-ejecuciones.txt"

# Ejecutable de prueba: simula ambas comprobaciones leyendo
# Contents/Resources/comportamiento desde la app que se ejecuta.
cat > "$TMP/simulador.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
extern char **environ;

static int leer_recurso(const char *raiz, const char *nombre, char *salida, size_t capacidad) {
    char fichero[4096];
    snprintf(fichero, sizeof fichero, "%s/Contents/Resources/%s", raiz, nombre);
    FILE *f = fopen(fichero, "r");
    if (!f) return 0;
    int correcto = fgets(salida, (int)capacidad, f) != NULL;
    fclose(f);
    if (!correcto) return 0;
    salida[strcspn(salida, "\r\n")] = '\0';
    return 1;
}

static void anotar(const char *ruta, const char *valor) {
    if (!ruta[0]) return;
    FILE *f = fopen(ruta, "a");
    if (f) { fprintf(f, "%s\n", valor); fclose(f); }
}

static int variable_permitida(const char *entrada) {
    static const char *permitidas[] = {
        "HOME", "PATH", "TMPDIR", "LANG", "BRIDA_ALMACEN_AISLADO"
    };
    const char *separador = strchr(entrada, '=');
    if (!separador) return 0;
    size_t largo = (size_t)(separador - entrada);
    for (size_t i = 0; i < sizeof permitidas / sizeof permitidas[0]; i++) {
        if (strlen(permitidas[i]) == largo && strncmp(entrada, permitidas[i], largo) == 0) return 1;
    }
    return 0;
}

static int revisar_entorno(const char *raiz) {
    char home_esperado[4096], tmpdir_esperado[4096];
    int correcto = 1;
    for (char **entrada = environ; *entrada; entrada++) {
        if (!variable_permitida(*entrada)) {
            const char *separador = strchr(*entrada, '=');
            int largo = separador ? (int)(separador - *entrada) : (int)strlen(*entrada);
            fprintf(stderr, "variable heredada no permitida: %.*s\n", largo, *entrada);
            correcto = 0;
        }
    }
    if (!leer_recurso(raiz, "home-esperado", home_esperado, sizeof home_esperado) ||
        !leer_recurso(raiz, "tmpdir-esperado", tmpdir_esperado, sizeof tmpdir_esperado)) {
        fputs("faltan valores de entorno esperados\n", stderr);
        return 0;
    }
    if (!getenv("HOME") || strcmp(getenv("HOME"), home_esperado) != 0 ||
        !getenv("PATH") || strcmp(getenv("PATH"), "/usr/bin:/bin:/usr/sbin:/sbin") != 0 ||
        !getenv("TMPDIR") || strcmp(getenv("TMPDIR"), tmpdir_esperado) != 0 ||
        !getenv("LANG") || strcmp(getenv("LANG"), "C") != 0 ||
        !getenv("BRIDA_ALMACEN_AISLADO") || strcmp(getenv("BRIDA_ALMACEN_AISLADO"), "1") != 0) {
        fputs("faltan valores explícitos de la lista blanca\n", stderr);
        correcto = 0;
    }
    return correcto;
}

int main(int argc, char **argv) {
    char ruta[4096], testigo[4096] = {0}, registro[4096] = {0};
    snprintf(ruta, sizeof ruta, "%s", argv[0]);
    for (int i = 0; i < 3; i++) {
        char *barra = strrchr(ruta, '/');
        if (!barra) return 0;
        *barra = '\0';
    }
    leer_recurso(ruta, "testigo-ruta", testigo, sizeof testigo);
    leer_recurso(ruta, "registro-ruta", registro, sizeof registro);
    anotar(testigo, argc > 1 ? argv[1] : "(sin argumento)");
    /* Los argumentos deben existir en el binario: instalar.sh los busca con grep. */
    if (argc > 1 && strcmp(argv[1], "--verificar-lectura-llavero-sin-ui") == 0) {
        /* La comprobación simulada se decide abajo, sin tocar el llavero. */
    }
    if (argc > 1 && strcmp(argv[1], "--autocomprobacion-instalacion") == 0) {
        /* La comprobación real la decide Contents/Resources/comportamiento. */
    }
    char fichero[4096], modo[32] = {0};
    snprintf(fichero, sizeof fichero, "%s/Contents/Resources/comportamiento", ruta);
    FILE *f = fopen(fichero, "r");
    if (f) { if (!fgets(modo, sizeof modo, f)) modo[0] = 0; fclose(f); }
    if (argc > 1 && strcmp(argv[1], "--verificar-lectura-llavero-sin-ui") == 0) {
        anotar(registro, argv[0]);
        if (strncmp(modo, "llavero-falla", 13) == 0) return 4;
        if (strncmp(modo, "sin-clave", 9) == 0) {
            /* El mensaje tiene que ser el que imprime la app real (FirmaBrida.swift):
             * instalar.sh exige «Lectura del llavero: OK» y no una variante. */
            puts("Lectura del llavero: OK (sin clave previa)");
            return 0;
        }
        puts("Lectura del llavero: OK");
        return 0;
    }
    if (argc > 1 && strcmp(argv[1], "--autocomprobacion-instalacion") == 0 &&
        strncmp(modo, "entorno-controlado", 18) == 0 && !revisar_entorno(ruta)) return 17;
    if (strncmp(modo, "fallo", 5) == 0) return 3;
    if (strncmp(modo, "falla-instalada", 15) == 0) {
        return strstr(ruta, ".brida-instalar.") ? 0 : 3;
    }
    if (strncmp(modo, "falla-promovida", 15) == 0) {
        /* Falla solo en su ruta definitiva: ni la copia de preparación ni el
         * staging de instalación (`.brida-instalar.`) lo ven fallar, y ya
         * instalada sí falla. Así se prueba la vuelta atrás de la promoción. */
        return (strstr(ruta, ".brida-instalar.") || strstr(ruta, "/preparacion/")) ? 0 : 3;
    }
    if (strncmp(modo, "cuelga", 6) == 0) { sleep(600); return 0; }
    return 0;
}
C
xcrun clang -O0 "$TMP/simulador.c" -o "$STUB" || { echo "no compila el simulador" >&2; exit 2; }

. "$RAIZ/scripts/identidad-firma.sh"

# Identidad estable de los casos con certificado: autofirmada y solo de esta prueba.
llavero_prueba_crear "$TMP" || { echo "no se pudo crear el llavero temporal de la prueba" >&2; exit 2; }

# Identidad de equipo (Apple Development), solo si se pide su llavero. Es la que
# firma las compilaciones publicadas y su Team ID, el «equipo esperado» de la
# puerta de firma: un certificado autofirmado no puede llevar Team ID.
IDENTIDAD_EQUIPO=""
EQUIPO_IDENTIDAD=""
if [ -n "$LLAVERO_EQUIPO" ]; then
    datos_equipo="$(llavero_prueba_identidad_equipo "$LLAVERO_EQUIPO")" \
        || { echo "no hay identidad «Apple Development» en $LLAVERO_EQUIPO" >&2; exit 2; }
    IDENTIDAD_EQUIPO="${datos_equipo% *}"
    EQUIPO_IDENTIDAD="${datos_equipo#* }"
    export BRIDA_TEAM_ID="$EQUIPO_IDENTIDAD"
fi

crear_app() {
    local destino="$1" version="$2" comportamiento="$3" id="${4:-dev.swon.brida}"
    local firma="${5:-adhoc}" version_corta="${6:-0.1.0}" requisito="${7:-}"
    /bin/rm -rf "$destino"
    mkdir -p "$destino/Contents/MacOS" "$destino/Contents/Resources/backend/bin"
    cp "$STUB" "$destino/Contents/MacOS/Brida"
    chmod 755 "$destino/Contents/MacOS/Brida"
    printf '%s\n' "$comportamiento" > "$destino/Contents/Resources/comportamiento"
    printf '%s\n' "$TESTIGO" > "$destino/Contents/Resources/testigo-ruta"
    printf '%s\n' "$REGISTRO_LLAVERO" > "$destino/Contents/Resources/registro-ruta"
    printf '%s\n' "$HOME" > "$destino/Contents/Resources/home-esperado"
    printf '%s\n' "$TMPDIR" > "$destino/Contents/Resources/tmpdir-esperado"
    cat > "$destino/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Brida</string>
    <key>CFBundleIdentifier</key><string>$id</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version_corta</string>
    <key>CFBundleVersion</key><string>$version</string>
</dict>
</plist>
PLIST
    case "$firma" in
        equipo)
            [ -n "$IDENTIDAD_EQUIPO" ] \
                || { echo "error: no hay identidad de equipo para firmar la fixture: $destino" >&2; exit 2; }
            /usr/bin/codesign --force --sign "$IDENTIDAD_EQUIPO" --keychain "$LLAVERO_EQUIPO" \
                --identifier "$id" --timestamp=none ${requisito:+--requirements "$requisito"} \
                "$destino" >/dev/null \
                || { echo "error: no se pudo firmar la fixture con la identidad de equipo: $destino" >&2; exit 2; }
            ;;
        adhoc-forjada)
            # Ataque: firma ad hoc que incrusta un requisito designado forjado
            # anclado a una hoja inventada. `--verify --strict` la acepta.
            printf 'designated => identifier "%s" and certificate leaf = H"%s"\n' \
                "$id" "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" > "$TMP/forjada.rq"
            /usr/bin/codesign --force --sign - --identifier "$id" \
                --requirements "$TMP/forjada.rq" "$destino" >/dev/null 2>&1 \
                || { echo "error: no se pudo firmar la fixture ad hoc forjada: $destino" >&2; exit 2; }
            ;;
        estable)
            identidad_guardar_requisito "$(identidad_esperada "$id" "$HOJA_PRUEBA")" "$TMP/requisito-fixture.rq"
            /usr/bin/codesign --force --sign "$IDENTIDAD_PRUEBA" --keychain "$LLAVERO_PRUEBA" \
                --identifier "$id" --timestamp=none --requirements "$TMP/requisito-fixture.rq" \
                "$destino" >/dev/null \
                || { echo "error: no se pudo firmar la fixture con la identidad estable: $destino" >&2; exit 2; }
            ;;
        *)
            /usr/bin/codesign --force --sign - --identifier "$id" "$destino" >/dev/null 2>&1 \
                || { echo "error: no se pudo firmar la fixture ad hoc: $destino" >&2; exit 2; }
            ;;
    esac
}

version_instalada() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$1/Contents/Info.plist" 2>/dev/null
}

version_corta_instalada() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null
}

contar() { /usr/bin/find "$CASOS" -maxdepth 1 -name "$1" 2>/dev/null | wc -l | tr -d ' '; }

# Primera copia de <patrón> cuya versión es <versión>; no depende del orden de find.
buscar_version() {
    /usr/bin/find "$CASOS" -maxdepth 1 -name "$1" 2>/dev/null | while IFS= read -r candidato; do
        if [ "$(version_instalada "$candidato")" = "$2" ]; then
            printf '%s\n' "$candidato"
            break
        fi
    done
}

_comprobar_ejecucion() { # <descripción> <código esperado: 0|fallo> comando [args...]
    local desc="$1" esperado="$2"
    shift 2
    local salida="$TMP/salida.txt" codigo=0
    "$@" >"$salida" 2>&1 || codigo=$?
    if { [ "$esperado" = 0 ] && [ "$codigo" -eq 0 ]; } \
        || { [ "$esperado" = fallo ] && [ "$codigo" -ne 0 ]; }; then
        ok "$desc"
    else
        ko "$desc (código $codigo)"
        sed -n '1,12p' "$salida" >&2
    fi
}

ejecutar() { # <descripción> <código esperado: 0|fallo> -- args...
    local desc="$1" esperado="$2"
    shift 2
    [ "$1" = "--" ] && shift
    _comprobar_ejecucion "$desc" "$esperado" "$INSTALADOR" "$@"
}

ejecutar_con_env() { # <descripción> <código esperado: 0|fallo> env-var=valor... comando [args...]
    local desc="$1" esperado="$2"
    shift 2
    _comprobar_ejecucion "$desc" "$esperado" /usr/bin/env -i \
        HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$TMPDIR" LANG=C \
        BRIDA_ALMACEN_AISLADO=1 \
        BRIDA_PROJECT_ROOT="${BRIDA_PROJECT_ROOT:-$RAIZ/..}" \
        BRIDA_REPO_ROOT="${BRIDA_REPO_ROOT:-${BRIDA_PROJECT_ROOT:-$RAIZ/..}}" \
        BRIDA_DATA_ROOT="${BRIDA_DATA_ROOT:-${BRIDA_REPO_ROOT:-${BRIDA_PROJECT_ROOT:-$RAIZ/..}}}" \
        BRIDA_BUILDS="${BRIDA_BUILDS:-${BRIDA_DATA_ROOT:-${BRIDA_REPO_ROOT:-${BRIDA_PROJECT_ROOT:-$RAIZ/..}}}/builds}" \
        BRIDA_TMP="${BRIDA_TMP:-${BRIDA_DATA_ROOT:-${BRIDA_REPO_ROOT:-${BRIDA_PROJECT_ROOT:-$RAIZ/..}}}/tmp}" \
        "$@"
}

mkdir -p "$CASOS"
DEST="$CASOS/Brida.app"
A1="$CASOS/uno.app"
A2="$CASOS/dos.app"
A3="$CASOS/tres.app"
A4="$CASOS/cuatro.app"
A5="$CASOS/cinco.app"
A6="$CASOS/seis.app"
MAL="$CASOS/mal.app"
OTRO="$CASOS/otro.app"

crear_app "$A1" 1 ok
crear_app "$A2" 2 ok
crear_app "$A3" 3 falla-instalada
crear_app "$A4" 4 cuelga
crear_app "$A5" 5 fallo
crear_app "$A6" 10 llavero-falla
crear_app "$MAL" 7 ok
/usr/bin/codesign --remove-signature "$MAL" >/dev/null 2>&1
crear_app "$OTRO" 6 ok dev.swon.brida.otro

# 1. Instalación en un destino vacío.
ejecutar "instala en un destino vacío" 0 -- --origen "$A1" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "1" ] && ok "la versión instalada es la 1" \
    || ko "la versión instalada no es la 1 ($(version_instalada "$DEST"))"
[ "$(contar 'Brida.app.respaldo-*')" = "0" ] && ok "sin versión anterior no hay respaldo" \
    || ko "apareció un respaldo sin versión anterior"

# 2. Sustitución con respaldo de la anterior.
: > "$REGISTRO_LLAVERO"
ejecutar "sustituye la 1 por la 2" 0 -- --origen "$A2" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "2" ] && ok "la versión instalada es la 2" \
    || ko "la versión instalada no es la 2"
if [ "$(wc -l < "$REGISTRO_LLAVERO" | tr -d ' ')" = "1" ] \
        && /usr/bin/grep -Fxq -- "$DEST/Contents/MacOS/Brida" "$REGISTRO_LLAVERO"; then
    ok "el preflight del llavero se ejecuta una vez, desde la app instalada"
else
    ko "el preflight del llavero no se ejecutó una vez desde la app instalada"
fi
[ "$(contar 'Brida.app.respaldo-*')" = "1" ] && ok "se conservó un respaldo" \
    || ko "no se conservó exactamente un respaldo"
RESPALDO="$(/usr/bin/find "$CASOS" -maxdepth 1 -name 'Brida.app.respaldo-*' | head -1)"
[ "$(version_instalada "$RESPALDO")" = "1" ] && ok "el respaldo contiene la versión 1" \
    || ko "el respaldo no contiene la versión 1"

# 3. Vuelta atrás manual, con un respaldo que lleva el icono que eligió la persona.
: > "$RESPALDO/Icon"$'\r'
/usr/bin/xattr -wx com.apple.FinderInfo \
    "0000000000000000040000000000000000000000000000000000000000000000" "$RESPALDO"
ejecutar "--revertir restaura la anterior, con su icono propio" 0 -- --destino "$DEST" --revertir
[ "$(version_instalada "$DEST")" = "1" ] && ok "la vuelta atrás dejó la versión 1" \
    || ko "la vuelta atrás no dejó la versión 1"
[ "$(contar 'Brida.app.revertida-*')" = "1" ] && ok "la versión sustituida se conservó" \
    || ko "no se conservó la versión sustituida"

# 4. Preparar de nuevo la 2 para probar los fallos de la nueva.
ejecutar "vuelve a instalar la 2" 0 -- --origen "$A2" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "2" ] && ok "parte de la versión 2" \
    || ko "no parte de la versión 2"

# 5. Dos fallos distintos: la copia preparada se rechaza sin tocar nada; una
#    app que solo falla ya instalada se revierte sola dejando rastro.
ejecutar "una copia preparada que falla se rechaza sin tocar el destino" fallo \
    -- --origen "$A5" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "2" ] && ok "el destino sigue en la versión 2" \
    || ko "el destino cambió con una copia que no supera la comprobación"
[ "$(contar 'Brida.app.fallida-*')" = "0" ] && ok "no se apartó nada antes de instalar" \
    || ko "se apartó una app que nunca llegó a instalarse"

# 5b. La lectura del llavero se hace desde la app YA instalada: si falla, la
#     nueva se aparta y se restaura sola la versión anterior, sin respaldo extra.
RESPALDOS_ANTES="$(contar 'Brida.app.respaldo-*')"
: > "$REGISTRO_LLAVERO"
ejecutar "una app cuya lectura del llavero falla se revierte sola tras instalarse" fallo \
    -- --origen "$A6" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "2" ] \
    && ok "tras el fallo del llavero queda la versión 2" \
    || ko "tras el fallo del llavero el destino no es la versión 2"
[ "$(contar 'Brida.app.respaldo-*')" = "$RESPALDOS_ANTES" ] \
    && ok "la restauración devuelve el respaldo sin crear otro" \
    || ko "la restauración dejó respaldos sobrantes"
[ -n "$(buscar_version 'Brida.app.fallida-*' 10)" ] \
    && ok "la app con fallo de llavero se apartó, no se borró" \
    || ko "no se apartó la app con fallo de llavero"
if [ "$(wc -l < "$REGISTRO_LLAVERO" | tr -d ' ')" = "1" ] \
        && /usr/bin/grep -Fxq -- "$DEST/Contents/MacOS/Brida" "$REGISTRO_LLAVERO"; then
    ok "el preflight se ejecutó una vez, desde la ruta instalada"
else
    ko "el preflight no se ejecutó una vez desde la ruta instalada"
fi
if /usr/bin/grep -q '/\.brida-instalar\.' "$REGISTRO_LLAVERO"; then
    ko "el preflight se ejecutó desde la copia temporal"
else
    ok "ningún preflight se ejecutó desde la copia temporal"
fi
ejecutar "una app que falla ya instalada se revierte sola" fallo \
    -- --origen "$A3" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "2" ] && ok "se restauró la versión 2" \
    || ko "no se restauró la versión 2 ($(version_instalada "$DEST"))"
FALLIDA="$(buscar_version 'Brida.app.fallida-*' 3)"
[ -n "$FALLIDA" ] && [ "$(version_instalada "$FALLIDA")" = "3" ] \
    && ok "la app fallida se apartó, no se borró" \
    || ko "no se apartó la app fallida con la versión 3"

# 6. La nueva se cuelga en la autocomprobación: timeout y vuelta atrás.
INICIO="$(date +%s)"
TIEMPO_AUTOCOMPROBACION=2 ejecutar "una app colgada agota el plazo y no toca el destino" fallo \
    -- --origen "$A4" --destino "$DEST"
FIN="$(date +%s)"
[ $((FIN - INICIO)) -le 15 ] && ok "el plazo de autocomprobación se respetó" \
    || ko "el plazo de autocomprobación no se respetó ($((FIN - INICIO)) s)"
[ "$(version_instalada "$DEST")" = "2" ] && ok "el destino conserva la versión 2" \
    || ko "el destino cambió tras el cuelgue"

# 6b. La autocomprobación recibe solo la lista blanca aunque el instalador
#     arranque con variables de carga dinámica, intérpretes y PATH contaminados.
ENTORNO_APP="$CASOS/entorno-controlado.app"
ENTORNO_DEST="$CASOS/entorno-controlado/Brida.app"
mkdir -p "$(dirname -- "$ENTORNO_DEST")" "$TMP/path-hostil"
crear_app "$ENTORNO_APP" 12 entorno-controlado
cat > "$TMP/bash-env.sh" <<'BASH_ENV'
export BRIDA_PRUEBA_BASH_ENV=inyectado
BASH_ENV
: > "$TESTIGO"
ejecutar_con_env "autocomprobación conserva solo el entorno permitido" 0 \
    PATH="$TMP/path-hostil:/usr/bin:/bin:/usr/sbin:/sbin" \
    DYLD_INSERT_LIBRARIES= DYLD_LIBRARY_PATH= DYLD_FRAMEWORK_PATH= \
    DYLD_FALLBACK_LIBRARY_PATH= DYLD_FALLBACK_FRAMEWORK_PATH= \
    DYLD_VERSIONED_LIBRARY_PATH= DYLD_VERSIONED_FRAMEWORK_PATH= DYLD_IMAGE_SUFFIX= \
    DYLD_ROOT_PATH= DYLD_PRINT_LIBRARIES= DYLD_PRINT_TO_FILE= \
    LD_PRELOAD= LD_LIBRARY_PATH= LD_AUDIT= LD_DEBUG= \
    BASH_ENV="$TMP/bash-env.sh" ENV="$TMP/env.sh" \
    PYTHONPATH="$TMP/pythonpath" PYTHONHOME="$TMP/pythonhome" \
    RUBYOPT= NODE_OPTIONS= PERL5OPT= JAVA_TOOL_OPTIONS= JDK_JAVA_OPTIONS= \
    GCONV_PATH="$TMP/gconv" NLSPATH="$TMP/nls" LC_ALL= \
    BRIDA_R3_INESPERADA=contaminada \
    "$INSTALADOR" --origen "$ENTORNO_APP" --destino "$ENTORNO_DEST"
if [ "$(/usr/bin/grep -Fc -- "--autocomprobacion-instalacion" "$TESTIGO")" -ge 2 ]; then
    ok "las autocomprobaciones pre y postinstalación verificaron la lista blanca"
else
    ko "no se registraron ambas autocomprobaciones del entorno"
fi

# 7. Origen sin firma y con otro bundle: no se toca el destino.
ejecutar "rechaza un origen sin firma" fallo -- --origen "$MAL" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "2" ] && ok "el destino sigue en la versión 2" \
    || ko "el destino cambió con un origen sin firma"
ejecutar "rechaza otro identificador de bundle" fallo -- --origen "$OTRO" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "2" ] && ok "el destino sigue en la versión 2" \
    || ko "el destino cambió con otro bundle"

# 7b. Una Brida instalada con otro identificador lo conserva: uno distinto perdería sus permisos.
PROPIO="$CASOS/propio"
mkdir -p "$PROPIO"
crear_app "$PROPIO/Brida.app" 1 ok org.ejemplo.brida
crear_app "$CASOS/propio-nuevo.app" 2 ok org.ejemplo.brida
ejecutar "no cambia el identificador de la app instalada" fallo -- --origen "$A2" --destino "$PROPIO/Brida.app"
if /usr/bin/grep -Fq 'BUNDLE_ID=org.ejemplo.brida' "$TMP/salida.txt" && [ "$(version_instalada "$PROPIO/Brida.app")" = "1" ]; then
    ok "dice con qué identificador empaquetar y no toca nada"
else
    ko "el rechazo no explica cómo conservar el identificador"
fi
ejecutar "actualiza la app que tiene otro identificador" 0 -- --origen "$CASOS/propio-nuevo.app" --destino "$PROPIO/Brida.app"

# 8. Origen igual al destino.
ejecutar "rechaza origen y destino iguales" fallo -- --origen "$DEST" --destino "$DEST"

# 9. Sin respaldo no hay vuelta atrás.
SOLO="$CASOS/solo"
mkdir -p "$SOLO"
ejecutar "instala en un destino sin respaldos" 0 -- --origen "$A1" --destino "$SOLO/Brida.app"
ejecutar "sin respaldo, --revertir falla" fallo -- --destino "$SOLO/Brida.app" --revertir

# 9b. Instalación limpia: si la clave todavía no existe, el preflight responde
#     «(sin clave previa)» y la instalación se completa.
LIMPIA="$CASOS/limpia"
mkdir -p "$LIMPIA"
crear_app "$CASOS/sin-clave.app" 11 sin-clave
ejecutar "una instalación sin clave previa en el llavero se completa" 0 \
    -- --origen "$CASOS/sin-clave.app" --destino "$LIMPIA/Brida.app"
[ "$(version_instalada "$LIMPIA/Brida.app")" = "11" ] \
    && ok "la instalación limpia dejó la versión 11" \
    || ko "la instalación limpia no dejó la versión 11"

# 9c. Vuelta atrás manual con un respaldo cuya lectura del llavero falla: se
#     restaura la versión instalada y el respaldo fallido queda apartado.
crear_app "$DEST.respaldo-29991231T000000Z" 10 llavero-falla
: > "$REGISTRO_LLAVERO"
ejecutar "--revertir con un respaldo cuya lectura del llavero falla se revierte sola" fallo \
    -- --destino "$DEST" --revertir
[ "$(version_instalada "$DEST")" = "2" ] \
    && ok "tras la vuelta atrás fallida queda la versión 2" \
    || ko "tras la vuelta atrás fallida el destino no es la versión 2"
[ -n "$(buscar_version 'Brida.app.fallida-*' 10)" ] \
    && ok "el respaldo con fallo de llavero se apartó, no se borró" \
    || ko "no se apartó el respaldo con fallo de llavero"
/usr/bin/grep -Fxq -- "$DEST/Contents/MacOS/Brida" "$REGISTRO_LLAVERO" \
    && ok "la vuelta atrás comprueba el llavero desde la ruta instalada" \
    || ko "la vuelta atrás no comprobó el llavero desde la ruta instalada"

# 10. Con la app abierta no se instala.
printf 'cuelga\n' > "$DEST/Contents/Resources/comportamiento"
"$DEST/Contents/MacOS/Brida" --autocomprobacion-instalacion >/dev/null 2>&1 &
PID_ABIERTO=$!
sleep 0.5
ejecutar "se niega a instalar con la app abierta" fallo -- --origen "$A1" --destino "$DEST"
kill -KILL "$PID_ABIERTO" 2>/dev/null || true
PID_ABIERTO=""
printf 'ok\n' > "$DEST/Contents/Resources/comportamiento"
[ "$(version_instalada "$DEST")" = "2" ] && ok "la app abierta no se sustituyó" \
    || ko "se sustituyó una app abierta"

# 11. Sin temporales sueltos en la carpeta del destino.
[ "$(contar '.brida-instalar.*')" = "0" ] && ok "no quedan temporales de instalación" \
    || ko "quedaron temporales .brida-instalar.*"

# 11b. Preparar y promover: la copia se verifica por la huella publicada, se
#      comprueba **quién la firma** antes de ejecutarla y la app instalada no se
#      toca hasta la promoción.
#
#      La puerta de firma tiene cuatro casos negativos, todos con el mismo
#      patrón: el binario de la fixture escribiría en $TESTIGO si llegara a
#      ejecutarse. Tras cada rechazo se comprueba que el testigo sigue vacío, que
#      la app instalada no cambió y que $PREPARACION no conserva ninguna copia.
PREPARACION="$CASOS/preparacion"
NUEVA_APP="$CASOS/nueva.app"
NUEVO_ZIP="$CASOS/Brida-2.0.0.zip"
# La copia buena se firma con la identidad de equipo (Apple Development) y un
# requisito designado explícito, que es lo que firma hoy una compilación
# publicada. Sin identidad de equipo, la puerta no puede aprobar nada y los
# casos positivos se declaran OMITIDOS (los negativos siempre se ejecutan).
REQUISITO_EQUIPO=""
if [ -n "$EQUIPO_IDENTIDAD" ]; then
    # El SHA-1 del certificado es la hoja con la que se ancla el requisito; el
    # TeamIdentifier es el equipo, que es otra cosa. Para la identidad de equipo,
    # ese SHA-1 es el propio identificador de la identidad.
    HOJA_EQUIPO="$(printf '%s' "$IDENTIDAD_EQUIPO" | /usr/bin/tr 'A-F' 'a-f')"
    REQUISITO_EQUIPO="$TMP/requisito-equipo.rq"
    identidad_guardar_requisito "$(identidad_esperada "dev.swon.brida" "$HOJA_EQUIPO")" "$REQUISITO_EQUIPO"
    crear_app "$NUEVA_APP" 20 ok dev.swon.brida equipo 2.0.0 "$REQUISITO_EQUIPO"
else
    crear_app "$NUEVA_APP" 20 ok dev.swon.brida adhoc 2.0.0
fi
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$NUEVA_APP" "$NUEVO_ZIP" >/dev/null
HUELLA_NUEVA="$(/usr/bin/shasum -a 256 "$NUEVO_ZIP" | /usr/bin/awk '{print $1}')"
HUELLA_FALSA="$(printf '0%.0s' $(seq 1 64))"

ejecutar "rechaza --preparar sin huella" fallo \
    -- --preparar "$NUEVO_ZIP" --preparacion "$PREPARACION" --destino "$DEST"
ejecutar "rechaza --preparar con una huella mal formada" fallo \
    -- --preparar "$NUEVO_ZIP" --huella "no-es-una-huella" --preparacion "$PREPARACION" --destino "$DEST"
ejecutar "rechaza --preparar con una huella que no coincide" fallo \
    -- --preparar "$NUEVO_ZIP" --huella "$HUELLA_FALSA" --preparacion "$PREPARACION" --destino "$DEST"
ejecutar "rechaza --preparar junto con --revertir" fallo \
    -- --preparar "$NUEVO_ZIP" --huella "$HUELLA_NUEVA" --preparacion "$PREPARACION" --destino "$DEST" --revertir
[ ! -d "$PREPARACION" ] && ok "una preparación rechazada no deja carpeta" \
    || ko "quedó carpeta de una preparación rechazada"

# Crea un paquete firmado de la forma pedida y devuelve su zip y su huella en
# las variables PAQUETE_ZIP y PAQUETE_HUELLA. El nombre del .app es único por
# caso para que find no confunda copias de casos distintos.
paquete_firmado() { # <nombre> <firma> <comportamiento> [requisito]
    local nombre="$1" firma="$2" comportamiento="$3" requisito="${4:-}"
    local app="$CASOS/$nombre.app" zip="$CASOS/$nombre.zip"
    crear_app "$app" 30 "$comportamiento" dev.swon.brida "$firma" 2.0.0 "$requisito"
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$zip" >/dev/null
    PAQUETE_ZIP="$zip"
    PAQUETE_HUELLA="$(/usr/bin/shasum -a 256 "$zip" | /usr/bin/awk '{print $1}')"
    # Cada caso negativo parte de una carpeta de preparación vacía: si un script
    # dejara una copia del caso anterior, la búsqueda de restos la atribuiría al
    # caso equivocado.
    /bin/rm -rf "$PREPARACION"
}

# Comprueba que un --preparar fallido no ejecutó el binario, no tocó la app
# instalada y no dejó copia preparada. <descripción>
sin_restos_de_ataque() {
    local desc="$1" ok_todo=1
    [ ! -s "$TESTIGO" ] || { ko "$desc: el binario del candidato llegó a ejecutarse"; ok_todo=0; }
    [ "$(version_instalada "$DEST")" = "2" ] \
        || { ko "$desc: la app instalada cambió"; ok_todo=0; }
    [ -z "$(/usr/bin/find "$PREPARACION" -maxdepth 3 -name '*.app' -type d 2>/dev/null | head -1)" ] \
        || { ko "$desc: quedó una copia preparada en $PREPARACION"; ok_todo=0; }
    [ "$ok_todo" -eq 1 ] && ok "$desc: no se ejecutó el binario, sin restos y sin tocar la instalada"
}

# Caso negativo 1: firma ad hoc con requisito designado falsificado. Es la
# evasión del hallazgo: `codesign --verify --strict` la acepta.
: > "$TESTIGO"
paquete_firmado "adhoc-forjada" "adhoc-forjada" ok
ejecutar "rechaza una firma ad hoc con requisito falsificado" fallo \
    -- --preparar "$PAQUETE_ZIP" --huella "$PAQUETE_HUELLA" --preparacion "$PREPARACION" --destino "$DEST"
sin_restos_de_ataque "adhoc con requisito falsificado"

# Caso negativo 2: el paquete declara un TeamIdentifier válido distinto del
# equipo esperado, que también tiene forma válida y se fija explícitamente.
if [ -n "$IDENTIDAD_EQUIPO" ]; then
    : > "$TESTIGO"
    EQUIPO_AJENO=AAAAAAAAAA
    [ "$EQUIPO_AJENO" != "$EQUIPO_IDENTIDAD" ] || EQUIPO_AJENO=BBBBBBBBBB
    if identidad_equipo_valido "$EQUIPO_AJENO" && [ "$EQUIPO_AJENO" != "$EQUIPO_IDENTIDAD" ]; then
        ejecutar_con_env "rechaza un TeamIdentifier válido distinto del esperado" fallo \
            "BRIDA_TEAM_ID=$EQUIPO_AJENO" "$INSTALADOR" --preparar "$NUEVO_ZIP" \
            --huella "$HUELLA_NUEVA" --preparacion "$PREPARACION" --destino "$DEST"
        sin_restos_de_ataque "TeamIdentifier distinto"
    else
        ko "no se pudo construir un TeamIdentifier distinto y válido para la fixture"
    fi
    # Y con la rotación de identidad autorizada: la autorización permite cambiar
    # de equipo, no saltarse la firma. Una ad hoc con requisito forjado sigue
    # rechazándose (es la evasión que se quiere impedir, con la vía de escape
    # abierta).
    : > "$TESTIGO"
    paquete_firmado "adhoc-forjada-rotacion" "adhoc-forjada" ok
    salida_rotacion="$TMP/salida-rotacion.txt"
    codigo_rotacion=0
    PERMITIR_ROTACION_IDENTIDAD=1 "$INSTALADOR" --preparar "$PAQUETE_ZIP" \
        --huella "$PAQUETE_HUELLA" --preparacion "$PREPARACION" --destino "$DEST" \
        >"$salida_rotacion" 2>&1 || codigo_rotacion=$?
    [ "$codigo_rotacion" -ne 0 ] \
        && ok "rechaza una firma ad hoc forjada incluso con rotación autorizada" \
        || { ko "con rotación autorizada se aceptó una firma ad hoc forjada (código $codigo_rotacion)"
             /usr/bin/sed -n '1,8p' "$salida_rotacion" >&2; }
    sin_restos_de_ataque "adhoc forjado con rotación"
else
    echo "OMITIDO el rechazo de otro TeamIdentifier: exige BRIDA_PRUEBA_LLAVERO_EQUIPO."
fi

# Caso negativo 3: el binario se modifica después de firmar. La firma deja de
# cubrir el contenido.
if [ -n "$IDENTIDAD_EQUIPO" ]; then
    : > "$TESTIGO"
    paquete_firmado "manipulada" equipo ok "$REQUISITO_EQUIPO"
    printf 'basura' >> "$CASOS/manipulada.app/Contents/MacOS/Brida"
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$CASOS/manipulada.app" "$CASOS/manipulada.zip" >/dev/null
    ejecutar "rechaza un paquete cuyo binario se manipuló tras firmar" fallo \
        -- --preparar "$CASOS/manipulada.zip" \
           --huella "$(/usr/bin/shasum -a 256 "$CASOS/manipulada.zip" | /usr/bin/awk '{print $1}')" \
           --preparacion "$PREPARACION" --destino "$DEST"
    sin_restos_de_ataque "binario modificado tras firmar"
else
    echo "OMITIDO el rechazo de un binario manipulado: exige BRIDA_PRUEBA_LLAVERO_EQUIPO."
fi

# Caso negativo 4: el paquete no lleva ninguna firma.
: > "$TESTIGO"
/bin/rm -rf "$PREPARACION"
paquete_firmado "sin-firma" adhoc ok
/usr/bin/codesign --remove-signature "$CASOS/sin-firma.app" >/dev/null 2>&1
/usr/bin/codesign --remove-signature "$CASOS/sin-firma.app/Contents/MacOS/Brida" >/dev/null 2>&1
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$CASOS/sin-firma.app" "$CASOS/sin-firma.zip" >/dev/null
ejecutar "rechaza un paquete sin firma" fallo \
    -- --preparar "$CASOS/sin-firma.zip" \
       --huella "$(/usr/bin/shasum -a 256 "$CASOS/sin-firma.zip" | /usr/bin/awk '{print $1}')" \
       --preparacion "$PREPARACION" --destino "$DEST"
sin_restos_de_ataque "paquete sin firma"

# Caso positivo: la copia firmada con la identidad de equipo se prepara y se
# promueve. Se usa un destino propio, ya ocupado por una instalación ad hoc de la
# versión 1, para no dejar el destino principal firmado con la identidad de
# equipo (los casos posteriores parten de una instalación ad hoc) y para poder
# comprobar la promoción, el respaldo y la vuelta atrás de verdad.
PREP_DEST="$CASOS/preparar-destino/Brida.app"
/bin/mkdir -p "$(dirname "$PREP_DEST")"
if [ -n "$IDENTIDAD_EQUIPO" ]; then
    ejecutar "instala la versión 1 en el destino de la promoción" 0 \
        -- --origen "$A1" --destino "$PREP_DEST"
    ejecutar "prepara la copia con la huella publicada" 0 \
        -- --preparar "$NUEVO_ZIP" --huella "sha256:$HUELLA_NUEVA" --preparacion "$PREPARACION" --destino "$PREP_DEST"
    [ "$(version_instalada "$PREP_DEST")" = "1" ] && ok "preparar no toca la app instalada" \
        || ko "preparar cambió la app instalada"
    PREPARADA="$(/usr/bin/find "$PREPARACION" -maxdepth 2 -name '*.app' -type d | head -1)"
    [ -n "$PREPARADA" ] && [ "$(version_corta_instalada "$PREPARADA")" = "2.0.0" ] \
        && ok "la copia preparada es la versión nueva" || ko "la copia preparada no es la versión nueva"
    ejecutar "rechaza promover una copia que no es más nueva" fallo \
        -- --promover "$A1" --destino "$PREP_DEST"
    [ "$(version_instalada "$PREP_DEST")" = "1" ] && ok "la app instalada sigue en la 1" \
        || ko "una copia no más nueva sustituyó la instalada"
    ejecutar "promueve la copia preparada" 0 -- --promover "$PREPARADA" --destino "$PREP_DEST"
    [ "$(version_corta_instalada "$PREP_DEST")" = "2.0.0" ] && ok "la versión promocionada es la 2.0.0" \
        || ko "la versión promocionada no es la 2.0.0"
    [ "$(/usr/bin/find "$CASOS/preparar-destino" -maxdepth 1 -name 'Brida.app.respaldo-*' | wc -l | tr -d ' ')" -ge 1 ] \
        && ok "la promoción conserva la versión anterior como respaldo" \
        || ko "la promoción no dejó respaldo de la versión anterior"
else
    echo "OMITIDO el caso positivo de --preparar: exige BRIDA_PRUEBA_LLAVERO_EQUIPO."
fi

# 11c. Una copia preparada que solo falla ya instalada se revierte sola.
FALLA_APP="$CASOS/falla-instalada-promovida.app"
FALLA_ZIP="$CASOS/Brida-2.1.0.zip"
if [ -n "$IDENTIDAD_EQUIPO" ]; then
    crear_app "$FALLA_APP" 22 falla-promovida dev.swon.brida equipo 2.1.0 "$REQUISITO_EQUIPO"
else
    crear_app "$FALLA_APP" 22 falla-promovida dev.swon.brida adhoc 2.1.0
fi
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$FALLA_APP" "$FALLA_ZIP" >/dev/null
HUELLA_FALLA="$(/usr/bin/shasum -a 256 "$FALLA_ZIP" | /usr/bin/awk '{print $1}')"
if [ -n "$IDENTIDAD_EQUIPO" ]; then
    ejecutar "prepara una copia que falla ya instalada" 0 \
        -- --preparar "$FALLA_ZIP" --huella "$HUELLA_FALLA" --preparacion "$PREPARACION" --destino "$PREP_DEST"
    PREPARADA_FALLA="$(/usr/bin/find "$PREPARACION" -maxdepth 2 -name '*.app' -type d | while IFS= read -r c; do
        [ "$(version_instalada "$c")" = "22" ] && { printf '%s\n' "$c"; break; }
    done)"
    [ -n "$PREPARADA_FALLA" ] && ok "la copia que falla quedó preparada" \
        || ko "no se encontró la copia que falla"
    ejecutar "una copia preparada que falla instalada se revierte sola" fallo \
        -- --promover "$PREPARADA_FALLA" --destino "$PREP_DEST"
    [ "$(version_corta_instalada "$PREP_DEST")" = "2.0.0" ] && ok "se restauró la versión anterior" \
        || ko "no se restauró la versión anterior"
    [ -n "$(/usr/bin/find "$CASOS/preparar-destino" -maxdepth 1 -name 'Brida.app.fallida-*' | while IFS= read -r c; do
        [ "$(version_instalada "$c")" = "22" ] && printf '%s\n' "$c"; done)" ] \
        && ok "la copia fallida se apartó, no se borró" || ko "no se apartó la copia fallida"
else
    echo "OMITIDO el caso de una copia preparada que falla: exige BRIDA_PRUEBA_LLAVERO_EQUIPO."
fi

# 11d. Un paquete sin aplicación se rechaza sin preparar nada.
SIN_APP="$CASOS/sin-app"
/bin/mkdir -p "$SIN_APP"
printf 'solo un texto\n' > "$SIN_APP/leeme.txt"
SIN_APP_ZIP="$CASOS/sin-app.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$SIN_APP" "$SIN_APP_ZIP" >/dev/null
HUELLA_SIN_APP="$(/usr/bin/shasum -a 256 "$SIN_APP_ZIP" | /usr/bin/awk '{print $1}')"
ejecutar "rechaza un paquete sin aplicación" fallo \
    -- --preparar "$SIN_APP_ZIP" --huella "$HUELLA_SIN_APP" --preparacion "$PREPARACION" --destino "$DEST"

# 12. Política del bundle de pruebas: identidad estable y sin copias de respaldo.
if EMPAQUETAR_VALIDAR=1 BUNDLE_ID=dev.swon.brida.pruebas FIRMA=adhoc \
        "$EMPAQUETADOR" >/dev/null 2>&1; then
    ko "acepta Brida Pruebas con firma ad hoc"
else
    ok "rechaza Brida Pruebas con firma ad hoc"
fi
if salida="$(EMPAQUETAR_VALIDAR=1 BUNDLE_ID=dev.swon.brida.pruebas \
        "$EMPAQUETADOR" 2>&1)" \
        && printf '%s\n' "$salida" | /usr/bin/grep -q 'firma=estable'; then
    ok "Brida Pruebas usa la identidad estable por defecto"
else
    ko "Brida Pruebas no usa la identidad estable por defecto"
fi
if EMPAQUETAR_VALIDAR=1 APP="$CASOS/Brida Pruebas.app.antes-20261126T093031Z" \
        "$EMPAQUETADOR" >/dev/null 2>&1; then
    ko "acepta empaquetar sobre una copia de respaldo"
else
    ok "rechaza empaquetar sobre una copia de respaldo"
fi

# 13. Identidad de firma frente a TCC: la política es pura comparación de
#     texto; el rechazo real se prueba con el certificado temporal.
if identidad_estable 'identifier "dev.swon.x" and certificate leaf = H"ab"'; then
    ok "un requisito anclado al certificado cuenta como identidad estable"
else
    ko "un requisito anclado al certificado no se reconoció como estable"
fi
if identidad_estable 'cdhash H"ab"'; then
    ko "la firma ad hoc se tomó por identidad estable"
else
    ok "la firma ad hoc no es una identidad estable"
fi
if identidad_compatible 'cdhash H"ab"' 'identifier "dev.swon.x" and certificate leaf = H"cd"'; then
    ok "pasar de ad hoc a identidad estable no pierde ningún permiso"
else
    ko "se bloqueó una mejora de ad hoc a identidad estable"
fi
if identidad_compatible 'identifier "dev.swon.x" and certificate leaf = H"ab"' \
        'identifier "dev.swon.x" and certificate leaf = H"cd"'; then
    ko "se aceptó un cambio de certificado que pierde el permiso de TCC"
else
    ok "un certificado distinto se rechaza como cambio de identidad"
fi
if identidad_compatible 'identifier "dev.swon.x" and certificate leaf = H"ab"' \
        'identifier "dev.swon.x" and certificate leaf = H"ab"'; then
    ok "el mismo requisito se acepta entre compilaciones"
else
    ko "el mismo requisito se rechazó"
fi
if [ "$(identidad_esperada 'dev.swon.x' 'abcdef')" = \
        'identifier "dev.swon.x" and certificate leaf = H"abcdef"' ]; then
    ok "el requisito canónico ancla identificador y certificado"
else
    ko "el requisito canónico no tiene la forma esperada"
fi

ESTABLE="$CASOS/estable.app"
ADHOC="$CASOS/adhoc.app"
crear_app "$ESTABLE" 8 ok dev.swon.brida estable
ejecutar "instala una app con identidad estable" 0 -- --origen "$ESTABLE" --destino "$DEST"
crear_app "$ADHOC" 9 ok dev.swon.brida adhoc
ejecutar "rechaza actualizar con ad hoc una app que ya tiene permisos" fallo \
    -- --origen "$ADHOC" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "8" ] \
    && ok "el destino conserva la versión con identidad estable" \
    || ko "el destino cambió con una actualización ad hoc"
PERMITIR_CAMBIO_IDENTIDAD=1 ejecutar "la variable antigua no autoriza rotación de certificado" fallo \
    -- --origen "$ADHOC" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "8" ] \
    && ok "la identidad estable se conserva con la variable antigua" \
    || ko "la variable antigua sustituyó la identidad estable"
PERMITIR_ROTACION_IDENTIDAD=1 ejecutar "con autorización explícita, la ad hoc se instala" 0 \
    -- --origen "$ADHOC" --destino "$DEST"
[ "$(version_instalada "$DEST")" = "9" ] \
    && ok "la actualización autorizada se instaló" \
    || ko "no se instaló la actualización autorizada"

if [ "$FALLOS" -eq 0 ]; then
    echo "Todas las pruebas de instalar.sh pasaron."
    exit 0
fi
echo "Fallaron $FALLOS comprobaciones de instalar.sh." >&2
exit 1
