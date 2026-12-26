#!/bin/sh
# preparar.sh <destino> <python> <identificador de la app> — deja en <destino> los programas que Brida necesita y macOS no trae, listos para
# firmarlos con la app: uv y uvx, que crean los entornos de los motores de Python, el auxiliar que da a las tareas en
# segundo plano acceso a los discos que la persona autoriza y la biblioteca con que llama.cpp oye con SherryOmni (`sherry/`).
#
# La versión de uv, su origen y su SHA-256 son los de backend/gestor_modelos/base_dependencias.json. Se descarga una sola vez,
# a la misma caché que el intérprete; sin red basta con que ya esté allí. <python> es el intérprete ya preparado de la app.
#
# BRIDA_CACHE_EMPAQUETADO cambia la carpeta de la caché.
set -eu
umask 022

if [ "$#" -ne 3 ]; then
    echo "uso: preparar.sh <destino> <python> <identificador de la app>" >&2
    exit 2
fi
DESTINO="$1"
PYTHON="$2"
IDENTIFICADOR="$3"
AQUI="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
BACKEND="$AQUI/../../backend/gestor_modelos"
CACHE="${BRIDA_CACHE_EMPAQUETADO:-$HOME/Library/Caches/Brida/empaquetado}"
if [ -e "$DESTINO" ]; then
    echo "error: el destino de las herramientas ya existe: $DESTINO" >&2
    exit 1
fi

dato() {
    "$PYTHON" -I -B -c 'import json, sys
piezas = json.load(open(sys.argv[1], encoding="utf-8"))["componentes"]
print(next(p for p in piezas if p["id"] == "uv")[sys.argv[2]])' "$BACKEND/base_dependencias.json" "$1"
}

huella_correcta() {
    [ -f "$1" ] && [ "$(/usr/bin/shasum -a 256 "$1" | /usr/bin/cut -d' ' -f1)" = "$SHA256" ]
}

VERSION="$(dato version_fijada)"
SHA256="$(dato sha256)"
ARCHIVO="$CACHE/uv-$VERSION-arm64.tar.gz"
mkdir -p "$CACHE"
TRABAJO="$(mktemp -d "$CACHE/herramientas.XXXXXX")"
trap 'rm -rf "$TRABAJO"' EXIT
trap 'exit 1' HUP INT TERM
if ! huella_correcta "$ARCHIVO"; then
    echo "==> Descargando uv $VERSION"
    /usr/bin/curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --retry 3 --output "$TRABAJO/uv.tar.gz" "$(dato origen)"
    if ! huella_correcta "$TRABAJO/uv.tar.gz"; then
        echo "error: la descarga de uv $VERSION no tiene el SHA-256 fijado en base_dependencias.json" >&2
        exit 1
    fi
    mv -f "$TRABAJO/uv.tar.gz" "$ARCHIVO"
fi

mkdir -p "$DESTINO" "$TRABAJO/uv"
/usr/bin/tar -xzf "$ARCHIVO" -C "$TRABAJO/uv" --strip-components 1
for programa in uv uvx; do
    cp "$TRABAJO/uv/$programa" "$DESTINO/$programa"
    chmod 755 "$DESTINO/$programa"
done
case "$(env -i HOME="$TRABAJO" PATH=/usr/bin:/bin "$DESTINO/uv" --version)" in
    "uv $VERSION" | "uv $VERSION "*) ;;
    *) echo "error: el uv preparado no es la versión $VERSION" >&2; exit 1 ;;
esac

ACCESO="$DESTINO/Acceso almacenamiento.app/Contents"
mkdir -p "$ACCESO/MacOS"
cp "$BACKEND/plantillas/acceso_almacenamiento.plist" "$ACCESO/Info.plist"
/usr/libexec/PlistBuddy -c "Add :BridaApp string $IDENTIFICADOR" -c "Add :BridaHuella string $(/usr/bin/shasum -a 256 \
    "$BACKEND/plantillas/acceso_almacenamiento.c" | /usr/bin/cut -d' ' -f1)" "$ACCESO/Info.plist"
/usr/bin/xcrun clang -arch arm64 -mmacosx-version-min=27.0 -O2 -Wall -Wextra \
    -framework CoreFoundation -framework Security \
    -o "$ACCESO/MacOS/acceso-almacenamiento" "$BACKEND/plantillas/acceso_almacenamiento.c"
sh "$AQUI/sherry/preparar.sh" "$DESTINO/sherry" "$PYTHON"
mkdir -p "$DESTINO/licencias"
cp "$AQUI"/licencias/*.txt "$DESTINO/licencias/"
echo "==> Herramientas de la app preparadas: uv $VERSION, acceso a los discos y oído de SherryOmni"
