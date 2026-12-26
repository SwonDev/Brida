#!/bin/bash
# Pasa el terminal a otra versión de Tern: seguir-version.sh v1.0.5 (también vale una rama, para ver venir la siguiente).
#
# Cambia `versiones.env`, parte del `Cargo.lock` de esa versión y comprueba que los parches siguen casando. Lo del bloqueo es
# obligatorio: Tern lleva bibliotecas modificadas que solo casan con las versiones exactas con las que se publicó.
# No compila. Al acabar dice qué ha cambiado en el código que imitamos (`seguido.txt`). `al-dia.sh` lo usa para hacerlo todo solo.
set -euo pipefail
cd "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
version=${1:?"falta la versión, por ejemplo v1.0.5"}
repositorio=${BRIDA_TERN_FUENTE:-https://github.com/stencil-hq/tern}
. ./versiones.env
anterior=$TERN_REVISION
temporal=$(mktemp -d)
trap 'rm -rf "$temporal"' EXIT
git -C "$temporal" init -q
git -C "$temporal" fetch -q --depth 1 "$repositorio" "$version"
revision=$(git -C "$temporal" rev-parse 'FETCH_HEAD^{commit}')
git -C "$temporal" fetch -q --depth 1 "$repositorio" "$anterior"
de() { git -C "$temporal" show "$revision:$1"; }

canal=$(de rust-toolchain.toml | sed -n 's/^channel = "\(.*\)"$/\1/p')
rust=$RUST_REVISION
if [ "$canal" != "$RUST_CANAL" ]; then
    rustup toolchain install "$canal" --profile minimal --component clippy,rustfmt
    rust=$(rustup run "$canal" rustc -vV | sed -n 's/^commit-hash: //p')
fi
{
    sed '/^[A-Z]/d' versiones.env
    printf 'TERN_VERSION=%s\nTERN_REVISION=%s\nTERN_ARBOL=%s\nRUST_CANAL=%s\nRUST_REVISION=%s\n' \
        "${version#v}" "$revision" "$(git -C "$temporal" rev-parse "$revision^{tree}")" "$canal" "$rust"
} > "$temporal/versiones.env"
cp "$temporal/versiones.env" versiones.env
de Cargo.lock > Cargo.lock
# Las que Tern lleva con avisos de seguridad ya corregidos van por delante de su bloqueo. `scripts/avisos.py` dice si falta alguna.
./compilar.sh cargo update -p pulldown-cmark -p serde_json -p url
. ../../App/scripts/rutas-brida.sh
cp "$BRIDA_BUILDS/terminal/copia/Cargo.lock" Cargo.lock

echo "Tern $TERN_VERSION → ${version#v}. Ahora: compilar.sh, App/scripts/licencias.py terminal y scripts/avisos.py."
echo "Si la prueba de humo dice que una sesión anterior sale vacía, sube VERSION en protocolo/src/lib.rs."
seguido=()
while IFS= read -r ruta; do seguido+=("$ruta"); done < <(grep -v '^#' seguido.txt)
git -C "$temporal" diff "$anterior" "$revision" -- "${seguido[@]}" > "$BRIDA_BUILDS/terminal/seguido.diff"
echo "Lo que ha cambiado en el código que imitamos (entero en $BRIDA_BUILDS/terminal/seguido.diff):"
git -C "$temporal" diff --stat "$anterior" "$revision" -- "${seguido[@]}"
