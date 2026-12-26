#!/bin/bash
# Mira si hay una versión nueva de Tern y, si funciona aquí, la deja puesta: al-dia.sh [--version v1.0.5]
#
# Trabaja en una copia aparte, así que un fallo no toca nada. Pasa los parches, la compilación, la prueba de humo (también con una
# sesión abierta por la versión de ahora), clippy, las pruebas, las licencias y los avisos de seguridad. Tarda: compila Tern entero.
#
#   0   Está al día, o la versión nueva acaba de entrar: queda en la rama local `terminal/tern-X.Y.Z`, sin publicar.
#   75  Hay algo que hacer, y lo dice cada vez: no entra sola, o su rama sigue sin unir. No repite lo que ya probó, salvo que haya
#       otra versión o cambie el terminal.
#
# Con todo en verde pero cambios en el código que imitamos (`seguido.txt`), deja la rama preparada y pide que alguien los lea.
set -euo pipefail
aqui=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
raiz=$(git -C "$aqui" rev-parse --show-toplevel)
. "$raiz/App/scripts/rutas-brida.sh"
. "$aqui/versiones.env"
fuente=${BRIDA_TERN_FUENTE:-https://github.com/stencil-hq/tern}
mia="$BRIDA_BUILDS/terminal-al-dia"
retenida() { echo "Tern: $*" >&2; exit 75; }
por_leer() { retenida "la ${version#v} funciona y está en la rama $rama, pero ha cambiado código que imitamos. Hay que leer $diferencia antes de fusionarla"; }

version=
[ "${1:-}" != --version ] || version=${2:?"falta la versión, por ejemplo v1.0.5"}
if [ -z "$version" ]; then
    # Sus otras etiquetas (`sdk/go/…`) y las previas no cuentan.
    version=$(git ls-remote --tags --refs "$fuente" 'refs/tags/v*' | sed -nE 's#.*refs/tags/(v[0-9]+\.[0-9]+\.[0-9]+)$#\1#p' | sort -V | tail -1) ||
        retenida "no se puede preguntar qué versiones hay"
    [ -n "$version" ] || retenida "no hay ninguna versión publicada en $fuente"
    if [ "$(printf 'v%s\n%s\n' "$TERN_VERSION" "$version" | sort -V | tail -1)" = "v$TERN_VERSION" ]; then
        echo "Tern $TERN_VERSION: al día"
        exit 0
    fi
fi
rama="terminal/tern-${version#v}"
diferencia="$mia/seguido-${version#v}.diff"
if git -C "$raiz" rev-parse -q --verify "refs/heads/$rama" >/dev/null; then
    [ ! -s "$diferencia" ] || por_leer
    retenida "la ${version#v} está en la rama $rama, con todo en verde: falta fusionarla"
fi
[ -z "$(git -C "$raiz" status --porcelain -- backend/terminal)" ] || retenida "hay cambios sin confirmar en backend/terminal"

# Lo que ya se probó con este mismo terminal no se vuelve a compilar.
ahora="$version $("$aqui/compilar.sh" huella)"
if [ "$(head -1 "$mia/informe.txt" 2>/dev/null)" = "$ahora" ]; then
    tail -n +2 "$mia/informe.txt" >&2
    exit 75
fi

copia="$mia/copia"
limpiar() {
    git -C "$raiz" worktree remove --force "$copia" 2>/dev/null || true
    git -C "$raiz" worktree prune
    rm -rf "$copia" "$mia/builds"
}
trap limpiar EXIT
limpiar
mkdir -p "$mia"
git -C "$raiz" worktree add -q --detach "$copia" HEAD
suya="$copia/backend/terminal"

no_entra() {
    { echo "$ahora"; echo "Tern $TERN_VERSION → ${version#v}: $1"; tail -n 25 "$mia/registro.txt"; } > "$mia/informe.txt"
    tail -n +2 "$mia/informe.txt" >&2
    echo "Todo lo que ha salido está en $mia/registro.txt" >&2
    exit 75
}
paso() {
    local que=$1
    shift
    echo "==> $que" | tee -a "$mia/registro.txt" >&2
    # Las rutas que exporta `rutas-brida.sh` son las de este árbol, no las de la copia.
    (cd "$copia" && env -u BRIDA_PROJECT_ROOT -u BRIDA_REPO_ROOT -u BRIDA_DATA_ROOT -u BRIDA_TMP BRIDA_BUILDS="$mia/builds" "$@") >> "$mia/registro.txt" 2>&1 || no_entra "no pasa: $que"
}

: > "$mia/registro.txt"
vieja=$("$aqui/compilar.sh" carpeta)
paso "los parches de Brida sobre la versión nueva" "$suya/seguir-version.sh" "$version"
export BRIDA_TERMINAL_ANTERIOR=
[ ! -x "$vieja/brida-terminal-sesion" ] || BRIDA_TERMINAL_ANTERIOR="$vieja/brida-terminal-sesion"
[ -n "$BRIDA_TERMINAL_ANTERIOR" ] || echo "Tern: no está compilada la versión de ahora, así que no se prueba una sesión suya" >&2
paso "compilar y la prueba de humo" "$suya/compilar.sh"
paso "clippy" "$suya/compilar.sh" cargo clippy --locked --release --workspace --all-targets --jobs "${CARGO_BUILD_JOBS:-4}" -- -D warnings
paso "las pruebas del terminal" "$suya/compilar.sh" cargo test --locked --release --workspace --jobs "${CARGO_BUILD_JOBS:-4}"
paso "apuntar las licencias" python3 App/scripts/licencias.py terminal
paso "las licencias" bash scripts/ci-pasos.sh licencias .
paso "los avisos de seguridad" bash scripts/ci-pasos.sh avisos .

git -C "$copia" switch -q -c "$rama"
git -C "$copia" add -A
git -C "$copia" commit -q -m "Terminal: Tern ${version#v}"
rm -f "$mia/informe.txt"
if [ -s "$mia/builds/terminal/seguido.diff" ]; then
    cp "$mia/builds/terminal/seguido.diff" "$diferencia"
    por_leer
fi
echo "Tern $TERN_VERSION → ${version#v}: entra. Está en la rama local $rama, con todo en verde"
