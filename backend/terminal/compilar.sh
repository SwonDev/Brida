#!/bin/bash
# El motor del terminal, compilado una sola vez por huella y listo para meterlo en la app.
#
#   compilar.sh             compila si hace falta e imprime la carpeta con el resultado
#   compilar.sh huella      la identidad de lo que se compilaría: nuestro código, Tern, los parches y el Rust
#   compilar.sh carpeta     dónde está o estaría el resultado, sin compilar
#   compilar.sh se-puede    si ya está compilado o están las herramientas para compilarlo, sin descargar nada
#   compilar.sh cargo …     lanza cargo sobre la copia montada: `compilar.sh cargo test --release`
#
# Hace falta rustup y, la primera vez, red: descarga Tern y su Rust nightly, y comprueba los dos con `versiones.env`.
# Quien no toque el terminal no necesita nada de esto: Brida compila, pasa sus pruebas y arranca sin él.
set -euo pipefail
aqui=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
. "$aqui/../../App/scripts/rutas-brida.sh"
. "$aqui/versiones.env"
mia="$BRIDA_BUILDS/terminal"
# El resultado lo comparten todas las copias del proyecto, como el resto de lo que descarga o prepara el empaquetado.
cache="${BRIDA_CACHE_EMPAQUETADO:-$HOME/Library/Caches/Brida/empaquetado}"
fallar() { echo "terminal: $*" >&2; exit 1; }

runtime="${BRIDA_RUST_RUNTIME:-$HOME/AI/runtimes/rust}"
if [ -d "$runtime/cargo" ]; then
    export RUSTUP_HOME="$runtime/rustup" CARGO_HOME="$runtime/cargo"
else
    export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}" CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"
fi

fuentes() { cd "$aqui" && LC_ALL=C find Cargo.toml Cargo.lock compilar.sh versiones.env humo motor protocolo sesion parches -type f | LC_ALL=C sort; }
huella() { fuentes | while IFS= read -r f; do printf '%s ' "$f"; /usr/bin/shasum -a 256 < "$aqui/$f"; done | /usr/bin/shasum -a 256 | cut -c1-16; }

preparar_rust() {
    # Un gestor de paquetes deja rustup en su propia carpeta: entonces ya está en el PATH.
    export RUSTUP_TOOLCHAIN="$RUST_CANAL" PATH="$CARGO_HOME/bin:$PATH"
    command -v rustup >/dev/null || fallar "falta rustup: https://rustup.rs"
    # Se pregunta por clippy y no por rustc: preguntar por rustc ya lo instala, pero sin las piezas que piden las pruebas.
    rustup component list --toolchain "$RUST_CANAL" --installed 2>/dev/null | grep '^clippy' >/dev/null || rustup toolchain install "$RUST_CANAL" --profile minimal --component clippy,rustfmt >&2
    [ "$(rustc -vV | sed -n 's/^commit-hash: //p')" = "$RUST_REVISION" ] || fallar "el Rust $RUST_CANAL no es el esperado"
}

# Tern en `tern/`, en su revisión exacta. Se comprueba el árbol, no solo el nombre de la revisión, y encima van los parches.
preparar_tern() {
    local marca="$TERN_REVISION $(cat "$aqui"/parches/*.patch | /usr/bin/shasum -a 256 | cut -c1-16)"
    [ "$(cat "$mia/copia/tern.marca" 2>/dev/null)" = "$marca" ] && return
    rm -rf "$mia/copia/tern" "$mia/copia/tern.marca"
    mkdir -p "$mia/copia/tern"
    (
        cd "$mia/copia/tern"
        git init -q
        # Venga de donde venga, abajo se comprueba que el código es el esperado.
        git -c protocol.version=2 fetch -q --depth 1 "${BRIDA_TERN_FUENTE:-https://github.com/stencil-hq/tern}" "$TERN_REVISION"
        [ "$(git rev-parse 'FETCH_HEAD^{tree}')" = "$TERN_ARBOL" ] || fallar "el código de Tern no es el esperado"
        git -c advice.detachedHead=false checkout -q FETCH_HEAD
        for parche in "$aqui"/parches/*.patch; do
            git apply --whitespace=nowarn "$parche" || fallar "$(basename "$parche") no casa con Tern $TERN_VERSION"
        done
        # Sus herramientas y su configuración de cargo no son nuestras: solo se usan las bibliotecas.
        rm -rf .git .cargo .omp bench docs sdk/plugins tools
    ) || exit 1
    printf '%s' "$marca" > "$mia/copia/tern.marca"
}

montar() {
    preparar_rust
    mkdir -p "$mia/copia"
    preparar_tern
    for pieza in humo motor protocolo sesion; do
        rsync -a --delete "$aqui/$pieza/" "$mia/copia/$pieza/"
    done
    cp "$aqui/Cargo.toml" "$aqui/Cargo.lock" "$mia/copia/"
    cd "$mia/copia"
    # El binario no lleva rutas de este Mac, y así sale igual en cualquiera.
    export CARGO_TARGET_DIR="$mia/target" MACOSX_DEPLOYMENT_TARGET=27.0 ZERO_AR_DATE=1 TERN_VERSION
    # El enlazador calcula el identificador del binario con las rutas de los objetos, aunque luego se quiten: `-S` no las apunta.
    # Separadas por \x1f, y no por espacios, porque las rutas pueden llevarlos.
    local separador=$'\x1f'
    export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$mia/copia=/terminal${separador}--remap-path-prefix=$mia/target=/target${separador}--remap-path-prefix=$CARGO_HOME=/cargo${separador}--remap-path-prefix=$RUSTUP_HOME=/rustup${separador}-Clink-arg=-Wl,-S"
}

integro() { [ -f "$1/SUMAS" ] && (cd "$1" && /usr/bin/shasum -a 256 -c --status SUMAS); }

compilar() {
    local destino="$cache/terminal-$1" sufijo=".$$"
    integro "$destino" && return
    montar
    echo "==> Compilando el terminal (Tern $TERN_VERSION, $RUST_CANAL)" >&2
    cargo build --locked --release --jobs "${CARGO_BUILD_JOBS:-4}" --target aarch64-apple-darwin >&2
    rm -rf "$destino$sufijo"
    mkdir -p "$destino$sufijo"
    cp "$CARGO_TARGET_DIR/aarch64-apple-darwin/release/libbrida_terminal.dylib" \
       "$CARGO_TARGET_DIR/aarch64-apple-darwin/release/brida-terminal-sesion" "$destino$sufijo/"
    if LC_ALL=C grep -rlF "$HOME/" "$destino$sufijo" >&2; then fallar "el binario lleva rutas de este Mac"; fi
    # Con los mismos archivos que irán en la app: lo que no pasa por aquí no se guarda ni se empaqueta.
    echo "==> Probando el terminal recién compilado" >&2
    "$CARGO_TARGET_DIR/aarch64-apple-darwin/release/brida-terminal-humo" "$destino$sufijo/libbrida_terminal.dylib" \
        "$destino$sufijo/brida-terminal-sesion" ${BRIDA_TERMINAL_ANTERIOR:+"$BRIDA_TERMINAL_ANTERIOR"} >&2 || {
        rm -rf "$destino$sufijo"
        fallar "lo compilado no pasa la prueba de humo"
    }
    (cd "$destino$sufijo" && /usr/bin/shasum -a 256 libbrida_terminal.dylib brida-terminal-sesion > SUMAS)
    rm -rf "$destino"
    mv "$destino$sufijo" "$destino"
}

case "${1:-}" in
    huella) huella ;;
    carpeta) printf '%s/terminal-%s\n' "$cache" "$(huella)" ;;
    se-puede) integro "$cache/terminal-$(huella)" || PATH="$CARGO_HOME/bin:$PATH" rustup toolchain list 2>/dev/null | grep "^$RUST_CANAL" >/dev/null ;;
    cargo) shift; montar; cargo "$@" ;;
    '') identidad=$(huella); compilar "$identidad"; printf '%s/terminal-%s\n' "$cache" "$identidad" ;;
    *) sed -n '2,13p' "$0" >&2; exit 2 ;;
esac
