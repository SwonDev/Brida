#!/bin/sh
# preparar.sh <destino> <python> — compila en <destino> la `libmtmd` con que llama.cpp oye con SherryOmni, lista para firmarla con la app.
#
# El oído de SherryOmni es el de Cohere Transcribe 2.0, que llama.cpp ya entiende, con otra conexión al modelo: `oido.patch`. El motor
# es el oficial, sin tocar, y carga esta biblioteca en vez de la suya (DYLD_LIBRARY_PATH). Las dos tienen que salir del mismo código:
# la versión, el commit y las huellas son los de la entrada `llamacpp-sherry` de backend/gestor_modelos/motores.json.
#
# BRIDA_CACHE_EMPAQUETADO cambia la carpeta de la caché, la misma que la de uv.
set -eu
umask 022
if [ "$#" -ne 2 ]; then
    echo "uso: preparar.sh <destino> <python>" >&2
    exit 2
fi
DESTINO="$1"
PYTHON="$2"
AQUI="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
REGISTRO="$AQUI/../../../backend/gestor_modelos/motores.json"
CACHE="${BRIDA_CACHE_EMPAQUETADO:-$HOME/Library/Caches/Brida/empaquetado}"

dato() {
    "$PYTHON" -I -B -c 'import json, sys
motor = json.load(open(sys.argv[1], encoding="utf-8"))["llamacpp-sherry"]
print(motor["origen"]["sha256"] if sys.argv[2] == "sha256_motor" else motor["biblioteca"][sys.argv[2]])' "$REGISTRO" "$1"
}
huella_correcta() {
    [ -f "$1" ] && [ "$(/usr/bin/shasum -a 256 "$1" | /usr/bin/cut -d' ' -f1)" = "$2" ]
}
trae() {   # trae <archivo> <dirección> <sha256>
    huella_correcta "$CACHE/$1" "$3" && return
    echo "==> Descargando $1"
    /usr/bin/curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 3 --output "$TRABAJO/$1" "$2"
    if ! huella_correcta "$TRABAJO/$1" "$3"; then
        echo "error: $1 no tiene el SHA-256 fijado en motores.json" >&2
        exit 1
    fi
    mv -f "$TRABAJO/$1" "$CACHE/$1"
}

VERSION="$(dato version)"
COMMIT="$(dato commit)"
mkdir -p "$CACHE"
TRABAJO="$(mktemp -d "$CACHE/sherry.XXXXXX")"
trap 'rm -rf "$TRABAJO"' EXIT
trap 'exit 1' HUP INT TERM
LLAMA=https://github.com/ggml-org/llama.cpp
trae "llama.cpp-$VERSION.tar.gz" "$LLAMA/archive/$COMMIT.tar.gz" "$(dato sha256_fuente)"
trae "llama-$VERSION-bin-macos-arm64.tar.gz" "$LLAMA/releases/download/$VERSION/llama-$VERSION-bin-macos-arm64.tar.gz" "$(dato sha256_motor)"

mkdir "$TRABAJO/fuente" "$TRABAJO/motor" "$TRABAJO/objetos"
/usr/bin/tar -xzf "$CACHE/llama.cpp-$VERSION.tar.gz" -C "$TRABAJO/fuente" --strip-components 1
/usr/bin/tar -xzf "$CACHE/llama-$VERSION-bin-macos-arm64.tar.gz" -C "$TRABAJO/motor" --strip-components 1
/usr/bin/patch -s -p1 -d "$TRABAJO/fuente" < "$AQUI/oido.patch"

# Las opciones de sus CMakeLists.txt, sin la ayuda de vídeo, que llama a ffmpeg y aquí no se usa.
compila() {   # compila <lenguaje> <opciones>: los archivos llegan por la entrada, uno por línea
    /usr/bin/xargs -P 4 -I {} sh -c 'fuente="$1"; objeto="$2/$(echo "$1" | tr / _).o"; raiz="$3"; shift 3
        /usr/bin/xcrun clang "$@" -arch arm64 -mmacosx-version-min=27.0 -O3 -DNDEBUG -fPIC -w -ffile-prefix-map="$raiz"=llama.cpp \
            -Itools/mtmd -Iggml/include -Iinclude -Ivendor -Ivendor/hash -c "$fuente" -o "$objeto"' \
        sh {} "$TRABAJO/objetos" "$TRABAJO/fuente" "$@"
}
cd "$TRABAJO/fuente"
{ ls tools/mtmd/mtmd*.cpp tools/mtmd/models/*.cpp | /usr/bin/grep -v -e '/mtmd-cli\.cpp$' -e '/mtmd-helper-video-ffmpeg\.cpp$'
  echo vendor/hash/hash.cpp; echo vendor/hash/sha1/sha1.c; } |
    compila -x c++ -std=gnu++17 -DGGML_BACKEND_SHARED -DGGML_SHARED -DGGML_USE_BLAS -DGGML_USE_CPU -DGGML_USE_METAL \
        -DLLAMA_BUILD -DLLAMA_SHARED -D_USE_MATH_DEFINES
printf '%s\n' vendor/hash/xxhash/xxhash.c vendor/hash/sha256/sha256.c vendor/wuffs/wuffs-image.c vendor/wuffs/wuffs-v0.4-impl.c |
    compila -x c -fvisibility=hidden
mkdir -p "$DESTINO"
/usr/bin/xcrun clang++ -dynamiclib -arch arm64 -mmacosx-version-min=27.0 -O3 -o "$DESTINO/libmtmd.1.dylib" "$TRABAJO"/objetos/*.o \
    -install_name @rpath/libmtmd.1.dylib -current_version 0.0.0 -compatibility_version 1.0.0 \
    -L"$TRABAJO/motor" -lllama -lggml -lggml-base -lggml-cpu -lggml-blas -lggml-metal
/usr/bin/xcrun strip -S "$DESTINO/libmtmd.1.dylib"

# El motor oficial tiene que arrancar con ella: si faltara un símbolo, no llegaría a decir su versión.
case "$(env -i HOME="$TRABAJO" PATH=/usr/bin:/bin DYLD_LIBRARY_PATH="$DESTINO" DYLD_PRINT_LIBRARIES=1 "$TRABAJO/motor/llama-server" --version 2>&1)" in
    *"$DESTINO/libmtmd.1.dylib"*"build ${VERSION#b}"*) ;;
    *) echo "error: llama.cpp $VERSION no arranca con la biblioteca de SherryOmni" >&2; exit 1 ;;
esac
echo "==> Oído de SherryOmni preparado para llama.cpp $VERSION"
