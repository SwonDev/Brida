#!/bin/sh
# preparar.sh <destino> — deja en <destino> el Python del control de Brida, listo para firmarlo con la app.
#
# Descarga una sola vez, a una caché fuera del repositorio, el intérprete que fija interprete.json y las ruedas que fija
# requisitos.txt, y comprueba siempre su SHA-256. Sin red basta con que la caché ya los tenga. Quita lo que el control no
# usa (Tk, IDLE, pip, cabeceras…), le impide cargar las bibliotecas que la persona tenga instaladas para su propio Python
# y compila la biblioteca, porque la app nunca escribe `.pyc` dentro de su bundle.
#
# BRIDA_CACHE_EMPAQUETADO cambia la carpeta de la caché.
set -eu
umask 022

if [ "$#" -ne 1 ]; then
    echo "uso: preparar.sh <destino>" >&2
    exit 2
fi
DESTINO="$1"
AQUI="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
CACHE="${BRIDA_CACHE_EMPAQUETADO:-$HOME/Library/Caches/Brida/empaquetado}"
if [ -e "$DESTINO" ]; then
    echo "error: el destino del intérprete ya existe: $DESTINO" >&2
    exit 1
fi

dato() {
    /usr/bin/plutil -extract "$1" raw -o - "$AQUI/interprete.json"
}

huella_correcta() {
    [ -f "$1" ] && [ "$(/usr/bin/shasum -a 256 "$1" | /usr/bin/cut -d' ' -f1)" = "$SHA256" ]
}

VERSION="$(dato version)"
SHA256="$(dato sha256)"
SERIE="${VERSION%.*}"
ARCHIVO="$CACHE/cpython-$VERSION-$(dato publicacion)-$(dato arquitectura).tar.gz"
mkdir -p "$CACHE/ruedas"
if ! huella_correcta "$ARCHIVO"; then
    echo "==> Descargando Python $VERSION"
    PARCIAL="$(mktemp "$CACHE/interprete.XXXXXX")"
    trap 'rm -f "$PARCIAL"' EXIT
    trap 'exit 1' HUP INT TERM
    /usr/bin/curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --retry 3 --output "$PARCIAL" "$(dato url)"
    if ! huella_correcta "$PARCIAL"; then
        echo "error: la descarga de Python $VERSION no tiene el SHA-256 fijado en interprete.json" >&2
        exit 1
    fi
    mv -f "$PARCIAL" "$ARCHIVO"
fi

mkdir -p "$DESTINO"
/usr/bin/tar -xzf "$ARCHIVO" -C "$DESTINO" --strip-components 1
PYTHON="$DESTINO/bin/python3"
BIBLIOTECA="$DESTINO/lib/python$SERIE"
SITIO="$BIBLIOTECA/site-packages"

instalar_ruedas() {
    "$PYTHON" -I -B -m pip --isolated --disable-pip-version-check --quiet install --no-index \
        --find-links "$CACHE/ruedas" --require-hashes --no-deps --no-compile --target "$DESTINO/ruedas" \
        --requirement "$AQUI/requisitos.txt"
}
if ! instalar_ruedas 2>/dev/null; then
    echo "==> Descargando las bibliotecas del control"
    rm -rf "$DESTINO/ruedas"
    "$PYTHON" -I -B -m pip --isolated --disable-pip-version-check --quiet download --only-binary :all: \
        --require-hashes --no-deps --dest "$CACHE/ruedas" --requirement "$AQUI/requisitos.txt"
    instalar_ruedas
fi

rm -rf "$SITIO" "$DESTINO/include" "$DESTINO/share" "$DESTINO/ruedas/bin"
mv "$DESTINO/ruedas" "$SITIO"
find "$DESTINO/bin" -mindepth 1 ! -name python3 ! -name "python$SERIE" -exec rm -f {} +
find "$DESTINO/lib" -mindepth 1 -maxdepth 1 ! -name "python$SERIE" -exec rm -rf {} +
for sobrante in ensurepip idlelib tkinter turtledemo turtle.py "config-$SERIE-darwin" \
                lib-dynload/_tkinter.*.so lib-dynload/_xxtestfuzz.*.so lib-dynload/xxsubtype.*.so; do
    # Sin comillas: los nombres de los módulos nativos llevan un comodín.
    (cd "$BIBLIOTECA" && rm -rf -- $sobrante)
done
# El evaluador de expresiones de Pillow no lo usa ninguna orden, y evalúa texto: fuera de la app no expone nada.
rm -f "$SITIO"/PIL/ImageMath.py "$SITIO"/PIL/_imagingmath.*
find "$DESTINO" -type d -name __pycache__ -prune -exec rm -rf {} +

mkdir -p "$DESTINO/licencias"
cp "$AQUI"/licencias/*.txt "$DESTINO/licencias/"
cat > "$SITIO/sitecustomize.py" <<'PY'
"""El Python de Brida viaja dentro de la app: un `.pyc` escrito junto a sus módulos invalidaría la firma."""
import sys

sys.dont_write_bytecode = True
PY
# Sin esto, un `pip install --user` de esta misma versión de Python taparía las bibliotecas que viajan en la app. `site` lo
# lee al arrancar, también cuando la app o el propio Python lanzan el intérprete sin pasar por python-control.
echo 'include-system-site-packages = false' > "$DESTINO/pyvenv.cfg"
"$PYTHON" -I -B -m compileall -q -j 4 --invalidation-mode unchecked-hash -s "$DESTINO" "$BIBLIOTECA"

CASA="$(mktemp -d "${TMPDIR:-/tmp}/brida-python.XXXXXX")"
trap 'rm -rf "$CASA"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p "$CASA/.local/lib/python$SERIE/site-packages"
echo 'raise SystemExit("error: el intérprete preparado carga las bibliotecas de la persona")' \
    > "$CASA/.local/lib/python$SERIE/site-packages/yaml.py"
env -i HOME="$CASA" PATH=/usr/bin:/bin "$PYTHON" - "$VERSION" <<'PY'
import ctypes  # noqa: F401
import importlib.util
import platform
import sqlite3  # noqa: F401
import ssl
import sys

import huggingface_hub  # noqa: F401
import packaging.version  # noqa: F401
import PIL.Image  # noqa: F401
import pypdfium2  # noqa: F401
import yaml  # noqa: F401

if platform.python_version() != sys.argv[1] or platform.machine() != "arm64":
    sys.exit(f"error: el intérprete preparado es {platform.python_version()} ({platform.machine()})")
if importlib.util.find_spec("PIL.ImageMath") or importlib.util.find_spec("PIL._imagingmath"):
    sys.exit("error: el intérprete preparado conserva PIL.ImageMath")
if not ssl.create_default_context().get_ca_certs():
    sys.exit("error: el intérprete preparado no encuentra los certificados raíz de macOS")
PY
echo "==> Python $VERSION preparado: $(/usr/bin/du -sk "$DESTINO" | /usr/bin/cut -f1) KiB"
