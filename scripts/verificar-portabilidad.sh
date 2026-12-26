#!/usr/bin/env bash
# Verifica que el código de Brida es portable y no contiene credenciales.
# Falla (código 1) si encuentra rutas personales (/Users/<nombre>), un volumen fijo
# (/Volumes/<nombre>), patrones de credenciales o archivos de
# credenciales (.env, claves privadas). Las rutas se buscan también en su forma
# escapada de JSON (\/Users\/x).
#
# Uso: scripts/verificar-portabilidad.sh [--raiz DIR] [--identidades]
#   --raiz DIR  árbol a analizar (por omisión, la raíz del proyecto de este script)
#   --identidades  salida estable por identidad: una línea por hallazgo con
#                  «categoría<TAB>archivo relativo<TAB>línea<TAB>columna». La columna es
#                  el inicio, en bytes y desde 1, de la coincidencia dentro de su línea
#                  («-» en archivos sensibles). No contiene el valor detectado ni ningún
#                  resumen suyo: la identidad no permite verificar el valor. Sustituye al
#                  informe y no imprime nada más.
#
# Fixtures sintéticos declarados: un archivo con la marca
# «portabilidad: fixture sintético» y su motivo declara que sus coincidencias son
# datos de mentira (redacción, placeholders de saneo, canarios de escáner). Se
# informan como AVISO (categoría, archivo:línea, sin valor) y no bloquean. La marca
# es por archivo y con motivo, nunca por carpeta: un directorio no exime nada.
#
# Códigos de salida: 0 sin hallazgos · 1 hallazgos · 2 uso incorrecto.
# Solo lee: no escribe nada en el árbol analizado. De una credencial informa archivo,
# línea y tipo con el valor enmascarado; la ruta del hallazgo también se enmascara:
# ningún valor con forma de token llega a stdout ni a stderr.
# Compatible con bash 3.2, find y grep de macOS (--null separa el nombre del archivo).
set -u
LC_ALL=C
export LC_ALL

# La ayuda es la cabecera del script: desde la línea 2 hasta «set -u» (sin incluirla).
ayuda() { sed -n '2,/^set -u$/{/^set -u$/!p;}' "$0"; }

# enmascarar TEXTO: tapa las ráfagas de 10 o más caracteres (el valor) y deja el contexto
# que no forma parte de la ráfaga ("password = ", "Bearer ", las comillas). Un JWT se
# tapa entero aunque sus segmentos sean cortos.
enmascarar() {
    printf '%s' "$1" | sed -E \
        -e 's/eyJ[A-Za-z0-9_-]{2,}(\.[A-Za-z0-9_-]{2,}){0,2}/****/g' \
        -e 's/[A-Za-z0-9._~+\/-]{10,}/****/g'
}

# enmascarar_ruta RUTA: igual que enmascarar, pero la barra no forma parte del valor: se
# enmascara componente a componente (la estructura de carpetas se conserva) y la
# extensión final se mantiene para que el hallazgo siga siendo localizable.
enmascarar_ruta() {
    printf '%s' "$1" | sed -E \
        -e 's/eyJ[A-Za-z0-9_-]{2,}(\.[A-Za-z0-9_-]{2,}){0,2}/****/g' \
        -e 's/\.([A-Za-z0-9]{1,8})$/@\1@/' \
        -e 's/[A-Za-z0-9._~+-]{10,}/****/g' \
        -e 's/@([A-Za-z0-9]{1,8})@/.\1/'
}

# coincidencias_linea ARCHIVO LINEA INDICADOR PATRON: imprime «desplazamiento:texto» de cada
# coincidencia del patrón en esa línea, en orden. El desplazamiento es en bytes desde el
# inicio de la línea (grep -b sobre una única línea). Solo se usa con --identidades.
coincidencias_linea() {
    sed -n "${2}p" "$1" | grep "-boE$3" -- "$4" 2>/dev/null
}

# escapar NOMBRE: un salto de línea, un retorno o un tabulador en el nombre del archivo
# se muestran como \n, \r y \t, para que un hallazgo ocupe siempre una sola línea.
escapar() {
    local t="$1" nl='\n' cr='\r' tab='\t'
    t="${t//$'\n'/$nl}"
    t="${t//$'\r'/$cr}"
    t="${t//$'\t'/$tab}"
    printf '%s' "$t"
}

RAIZ=""
IDENTIDADES=0
while [ $# -gt 0 ]; do
    case "$1" in
        --raiz)
            [ $# -ge 2 ] || { echo "falta el valor de --raiz" >&2; exit 2; }
            RAIZ="$2"
            shift 2
            ;;
        --raiz=*) RAIZ="${1#--raiz=}"; shift ;;
        --identidades) IDENTIDADES=1; shift ;;
        -h|--ayuda) ayuda; exit 0 ;;
        *) echo "opción desconocida: $(enmascarar_ruta "$1")" >&2; ayuda >&2; exit 2 ;;
    esac
done

[ -n "$RAIZ" ] || RAIZ="$(dirname -- "$0")/.."
[ -d "$RAIZ" ] || { echo "no existe la raíz: $(enmascarar_ruta "$RAIZ")" >&2; exit 2; }
RAIZ="$(CDPATH= cd -- "$RAIZ" && pwd -P)"

# Carpetas que no forman parte del código versionable (las mismas que ignora .gitignore,
# incluidos los árboles de trabajo de la orquestación). Si .gitignore ignora un directorio
# nuevo, se añade aquí y a las pruebas: builds/ y tmp/ guardan decenas de gigas y el
# verificador no puede recorrerlos.
PODA=( \( -name .git -o -name .build -o -name DerivedData -o -name .swiftpm \
    -o -name xcuserdata -o -name __pycache__ -o -name .ruff_cache -o -name .venv \
    -o -name target -o -name .playwright-mcp -o -name capturas -o -name evidencia \
    -o -name evidencias -o -name criticas -o -name builds -o -name tmp \
    -o -name almacen-bases -o -name .commandcode -o -name .impeccable \
    -o -name .idea -o -name .vscode \) -prune -o )

# Archivos que no se analizan: este script, sus pruebas y los artefactos ignorados.
EXCL=( ! -name verificar-portabilidad.sh ! -path '*/scripts/pruebas/*'
    ! -name '*.log' ! -name '*.pyc' )

# Código y configuración: ahí se exigen rutas portables.
CODIGO=( \( -name '*.swift' -o -name '*.m' -o -name '*.mm' -o -name '*.h' -o -name '*.c'
    -o -name '*.py' -o -name '*.sh' -o -name '*.bash' -o -name '*.zsh'
    -o -name '*.js' -o -name '*.ts' -o -name '*.tsx' -o -name '*.jsx'
    -o -name '*.json' -o -name '*.yml' -o -name '*.yaml' -o -name '*.toml'
    -o -name '*.plist' -o -name '*.xcconfig' -o -name '*.entitlements'
    -o -name '*.pbxproj' -o -name '*.xcscheme' -o -name '*.strings' \) )

# Árboles de prueba y sus fixtures: contienen rutas de ejemplo a propósito. Es la
# convención del repositorio para datos de prueba (App/Tests, App/UITests, fixtures/ y
# cualquier */pruebas). Solo se podan para las rutas personales; una credencial se busca
# también dentro: solo un fixture declarado con marca los exime.
PRUEBAS=( \( -name Tests -o -name UITests -o -name pruebas \
    -o -name Fixtures -o -name fixtures \) -prune -o )

# Separador de ruta tolerante al escape de JSON: cero, una o dos barras invertidas antes
# de cada barra. Así se detecta igual «/Users/x» que «\/Users\/x» o «\\/Users\\/x».
SEP='\\{0,2}/'
PATRON_USUARIOS="${SEP}Users${SEP}[A-Za-z0-9._-]+"
# El volumen del sistema (/System/Volumes/Data) se reconoce aparte para poder eximirlo:
# es una ruta del sistema operativo, no un volumen fijo del entorno de desarrollo.
PATRON_VOLUMENES="(System${SEP}Volumes${SEP}[A-Za-z0-9._-]+)|(${SEP}Volumes${SEP}[A-Za-z0-9._-]+)"

# Exenciones exactas, en forma literal o escapada: /Users/Shared y /Users/runner no
# identifican a una persona y /System/Volumes/<x> es el volumen del sistema. La exención es
# precisa: /Users/SharedX sigue siendo un hallazgo.
EXENTO_USUARIOS='^\\{0,2}/Users\\{0,2}/(Shared|runner)$'
EXENTO_SISTEMA='^System\\{0,2}/Volumes\\{0,2}/'

# Fixtures sintéticos declarados por archivo: la marca «portabilidad: fixture
# sintético» con su motivo. Solo por archivo, nunca por carpeta: un
# .portabilidad-fixtures vecino no exime nada.
MARCA_FIXTURE="portabilidad: fixture sintético"
FIXTURES="$(
    find "$RAIZ" "${PODA[@]}" -type f "${EXCL[@]}" \
        -exec grep -lIF -- "$MARCA_FIXTURE" {} + 2>/dev/null |
        awk -v base="$RAIZ/" 'index($0, base) == 1 { print substr($0, length(base) + 1); next } { print }' |
        sort -u
)"

es_fixture() {
    [ -n "$FIXTURES" ] || return 1
    printf '%s\n' "$FIXTURES" | grep -Fxq -- "$1"
}

# buscar INDICADOR PATRON ALCANCE [sin-pruebas]: coincidencias "archivo\0línea:texto" de
# un patrón ERE. INDICADOR: "i" para ignorar mayúsculas o vacío. ALCANCE: codigo | todos.
# --null cierra el nombre del archivo con NUL, así un salto de línea en el nombre no
# parte el registro (en el grep de macOS -Z no es --null, sino --decompress).
buscar() {
    local flags="-HnIoE$1" poda
    if [ "${4:-}" = sin-pruebas ]; then
        poda=("${PODA[@]}" "${PRUEBAS[@]}")
    else
        poda=("${PODA[@]}")
    fi
    if [ "$3" = codigo ]; then
        find "$RAIZ" "${poda[@]}" -type f "${EXCL[@]}" "${CODIGO[@]}" \
            -exec grep "$flags" --null -- "$2" {} + 2>/dev/null
    else
        find "$RAIZ" "${poda[@]}" -type f "${EXCL[@]}" \
            -exec grep "$flags" --null -- "$2" {} + 2>/dev/null
    fi
}

# formatear CATEGORIA [INDICADOR PATRON]: convierte cada registro "archivo\0línea:texto" en
# un hallazgo de una sola línea. La ruta se escapa y se enmascara; el texto de una
# credencial también. Un registro sin la forma «línea:texto» se informa sin ubicación y sin
# valor. En un fixture declarado, la coincidencia se informa como AVISO con
# ubicación y sin valor, y no bloquea.
#
# Con --identidades, la columna es el inicio de la coincidencia dentro de su línea (bytes,
# desde 1). Las coincidencias de una misma línea llegan en orden: se localizan con el mismo
# patrón sobre la línea y cada registro toma la siguiente coincidencia con su mismo texto.
# Las coincidencias que se omiten (exenciones, fixtures) tienen un texto que no se informa,
# así que no desplazan la búsqueda. Un registro sin coincidencia localizable da columna 0 y
# un aviso en stderr: no debería ocurrir, y las pruebas lo vigilan.
formatear() {
    local cat="$1" ind="${2:-}" pat="${3:-}" nombre resto rel cruda
    local clave="" lista="" l p=0 col=0
    local -a desps txts
    desps=()
    txts=()
    while IFS= read -r -d '' nombre; do
        IFS= read -r resto || [ -n "$resto" ] || continue
        cruda="${nombre#"$RAIZ"/}"
        rel="$(enmascarar_ruta "$(escapar "$cruda")")"
        if [ "${resto%%:*}" = "$resto" ]; then
            if [ "$IDENTIDADES" = 1 ]; then
                printf '%s\t%s\t%s\t%s\n' "$cat" "(sin ubicación)" "-" "-"
            else
                printf 'FALLO  %-22s %s  %s\n' "$cat" "(sin ubicación)" "(valor enmascarado) ****"
            fi
            continue
        fi
        LINEA="${resto%%:*}"
        TEXTO="${resto#*:}"
        case "$cat" in
            rutas-personales)
                [[ "$TEXTO" =~ $EXENTO_USUARIOS ]] && continue ;;
            volumen-fijo)
                [[ "$TEXTO" =~ $EXENTO_SISTEMA ]] && continue ;;
        esac
        if es_fixture "$cruda"; then
            [ "$IDENTIDADES" = 1 ] && continue
            printf 'AVISO  %-22s %s:%s  (fixture sintético declarado; valor oculto)\n' "$cat" "$rel" "$LINEA"
            continue
        fi
        if [ "$IDENTIDADES" = 1 ]; then
            if [ "$clave" != "$nombre|$LINEA" ]; then
                clave="$nombre|$LINEA"
                lista="$(coincidencias_linea "$nombre" "$LINEA" "$ind" "$pat")"
                desps=()
                txts=()
                p=0
                while IFS= read -r l; do
                    [ -n "$l" ] || continue
                    desps+=("${l%%:*}")
                    txts+=("${l#*:}")
                done <<< "$lista"
            fi
            col=0
            while [ "$p" -lt "${#txts[@]}" ]; do
                if [ "${txts[$p]}" = "$TEXTO" ]; then
                    col=$(( desps[p] + 1 ))
                    p=$((p + 1))
                    break
                fi
                p=$((p + 1))
            done
            [ "$col" -gt 0 ] || echo "columna no localizada en $rel:$LINEA" >&2
            printf '%s\t%s\t%s\t%s\n' "$cat" "$rel" "$LINEA" "$col"
            continue
        fi
        case "$cat" in
            rutas-personales|volumen-fijo) ;;
            *) TEXTO="(valor enmascarado) $(enmascarar "$TEXTO")" ;;
        esac
        printf 'FALLO  %-22s %s:%s  %s\n' "$cat" "$rel" "$LINEA" "$TEXTO"
    done
}

# secreto CATEGORIA INDICADOR PATRON: credencial; el valor sale enmascarado.
secreto() {
    buscar "$2" "$3" todos | formatear "credencial-$1" "$2" "$3"
}

# archivos sensibles por nombre (no por contenido).
archivos_sensibles() {
    find "$RAIZ" "${PODA[@]}" -type f \
        \( -name .env -o -name '.env.*' -o -name '*.pem' -o -name '*.p12' \
        -o -name '*.pfx' -o -name '*.key' -o -name '*.keychain' \
        -o -name id_rsa -o -name id_ed25519 \) \
        ! -name .env.example ! -name .env.sample ! -name .env.template \
        -print0 2>/dev/null |
    while IFS= read -r -d '' l; do
        if [ "$IDENTIDADES" = 1 ]; then
            printf '%s\t%s\t%s\t%s\n' "archivo-sensible" \
                "$(enmascarar_ruta "$(escapar "${l#"$RAIZ"/}")")" "-" "-"
        else
            printf 'FALLO  %-22s %s  %s\n' "archivo-sensible" \
                "$(enmascarar_ruta "$(escapar "${l#"$RAIZ"/}")")" "(nombre de archivo de credenciales)"
        fi
    done
}

HALLAZGOS="$(
    {
        # Rutas personales en el código que se distribuye, en forma literal o escapada.
        # /Users/Shared y el /Users/runner de la CI no identifican a una persona; los
        # fixtures de prueba tampoco son código.
        buscar "" "$PATRON_USUARIOS" codigo sin-pruebas | formatear rutas-personales "" "$PATRON_USUARIOS"
        # Cualquier volumen fijo escrito a mano.
        buscar "" "$PATRON_VOLUMENES" codigo sin-pruebas | formatear volumen-fijo "" "$PATRON_VOLUMENES"

        # Credenciales por patrón.
        secreto clave-privada "" '-----BEGIN ((RSA|EC|DSA|OPENSSH|PGP|ENCRYPTED) )?PRIVATE KEY'
        secreto clave-aws "" 'AKIA[0-9A-Z]{16}'
        secreto token-github "" 'gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,}'
        secreto token-huggingface "" '(^|[^A-Za-z0-9_])hf_[A-Za-z0-9]{30,}'
        secreto token-openai-anthropic "" '(^|[^A-Za-z0-9])sk-(ant-)?[A-Za-z0-9_-]{20,}'
        secreto token-slack "" 'xox[abprs]-[A-Za-z0-9-]{10,}'
        secreto clave-google "" 'AIza[0-9A-Za-z_-]{35}'
        secreto token-bearer "" 'Bearer[[:space:]]+[A-Za-z0-9._~+/-]{20,}'
        secreto token-jwt i '(eyJ[A-Za-z0-9_-]{5,}\.eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,})|(jwt|json[_-]?web[_-]?token)[\"'\'']?[[:space:]]*[:=][[:space:]]*[\"'\''][^\"'\''[:space:]]{12,}[\"'\'']'
        secreto asignacion-secreta i '(password|passwd|client_secret|api[_-]?key|secret[_-]?key|access[_-]?token)[\"'\'']?[[:space:]]*[:=][[:space:]]*[\"'\''][^\"'\''[:space:]]{12,}[\"'\'']'

        archivos_sensibles
    }
)"
FALLOS="$(printf '%s\n' "$HALLAZGOS" | grep '^FALLO' || true)"
AVISOS_FICHA="$(printf '%s\n' "$HALLAZGOS" | grep '^AVISO' || true)"
EN_FIXTURE="$(printf '%s\n' "$HALLAZGOS" | grep -c '^AVISO' || true)"
DECLARADOS="$(printf '%s\n' "$FIXTURES" | grep -c . || true)"

# Avisos: documentos Markdown con rutas personales o de un volumen fijo.
# No bloquean; cada documento se cuenta una vez, con el nombre separado por NUL.
AVISOS="$(
    find "$RAIZ" "${PODA[@]}" -type f -name '*.md' \
        -exec grep -HnIo --null -E "$PATRON_USUARIOS|$PATRON_VOLUMENES" {} + 2>/dev/null |
    while IFS= read -r -d '' nombre; do
        IFS= read -r resto || [ -n "$resto" ] || continue
        [[ "${resto#*:}" =~ $EXENTO_SISTEMA ]] && continue
        printf '%s\0' "$nombre"
    done | sort -uz | tr -cd '\000' | wc -c | tr -d ' '
)"

# Con --identidades la salida es solo la lista de identidades: sin cabecera, sin
# recuento y sin ningún valor. El código de salida no cambia.
if [ "$IDENTIDADES" = 1 ]; then
    if [ -n "$HALLAZGOS" ]; then
        printf '%s\n' "$HALLAZGOS"
        exit 1
    fi
    exit 0
fi

echo "Verificación de portabilidad: $(enmascarar_ruta "$RAIZ")"
if [ -n "$FALLOS" ]; then
    printf '%s\n' "$FALLOS"
    echo
    echo "Hallazgos por categoría:"
    printf '%s\n' "$FALLOS" | sed -E 's/^FALLO +([^ ]+) .*/  \1/' | sort | uniq -c
fi
if [ -n "$AVISOS_FICHA" ]; then
    printf '%s\n' "$AVISOS_FICHA"
fi

N="$(printf '%s' "$FALLOS" | grep -c . 2>/dev/null)"
[ -n "$FALLOS" ] || N=0
echo
echo "Avisos (no bloquean): $AVISOS documento(s) Markdown con rutas personales o de un volumen fijo."
echo "Fixtures declarados (no bloquean): $DECLARADOS archivo(s); $EN_FIXTURE hallazgo(s) informados como aviso."
if [ "$N" -eq 0 ]; then
    echo "Resultado: OK, sin hallazgos."
    exit 0
fi
echo "Resultado: FALLO, $N hallazgo(s)."
exit 1
