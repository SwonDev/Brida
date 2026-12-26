#!/bin/bash
# Pasos de comprobación sobre un checkout. Se lanzan a mano (CONTRIBUTING.md) o desde
# .github/workflows/ci.yml, que usa parte de ellos.
# Uso: scripts/ci-pasos.sh contratos|portabilidad|licencias|avisos|codigo <checkout>
# Ejecuta las copias del propio checkout y devuelve su código sin traducirlo (2: uso).
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

uso() { echo "uso: ci-pasos.sh contratos|portabilidad|licencias|avisos|codigo <checkout>" >&2; exit 2; }
[ $# -eq 2 ] || uso
raiz=$(CDPATH= cd -- "$2" 2>/dev/null && pwd -P) || uso

# No se lanza python3 a ciegas. Se resuelve un intérprete 3.11 o superior, en este orden; si
# python3 (el del PATH) alcanza 3.11 se usa. Imprime su ruta; sale con 1 si no hay ninguno.
elegir_python() {
    local cand hallado interp=""
    for cand in python3.15 python3.14 python3.13 python3.12 python3.11; do
        if hallado=$(command -v "$cand" 2>/dev/null); then interp="$hallado"; break; fi
    done
    if [ -z "$interp" ] && command -v python3 >/dev/null 2>&1 \
            && python3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' >/dev/null 2>&1; then
        interp=python3
    fi
    [ -n "$interp" ] || return 1
    printf '%s\n' "$interp"
}
falta_interprete() {
    echo "ci-pasos.sh $1: no hay un intérprete Python 3.11 o superior en el PATH (se probaron python3.15, python3.14, python3.13, python3.12, python3.11 y python3). Instala uno o amplía el PATH." >&2
    exit 1
}

case "$1" in
    contratos)
        "$raiz/scripts/verificar-contratos.sh" "$raiz"
        # Lo que la app lee del catálogo del servicio se genera: al juntar dos ramas puede quedar a medias sin que choque nada.
        interp=$(elegir_python) || falta_interprete contratos
        "$interp" -B "$raiz/App/scripts/generar-catalogo-operaciones.py" --comprobar || {
            echo "contratos: el catálogo de la app no está al día; ejecuta App/scripts/generar-catalogo-operaciones.py" >&2
            exit 1
        }
        ;;
    portabilidad)
        exec "$raiz/scripts/verificar-portabilidad.sh" --raiz "$raiz"
        ;;
    licencias)
        interp=$(elegir_python) || falta_interprete licencias
        exec "$interp" -I -B "$raiz/App/scripts/licencias.py" --raiz "$raiz" comprobar
        ;;
    avisos)
        # Consulta la base pública de avisos (OSV): es el único paso que necesita red.
        interp=$(elegir_python) || falta_interprete avisos
        exec "$interp" -B "$raiz/scripts/avisos.py"
        ;;
    codigo)
        # Lo que falla al ejecutarse (sintaxis, nombres sin definir, claves repetidas y formatos o
        # comparaciones imposibles) y los textos sin traducir.
        cd "$raiz"
        uv run --frozen ruff check --select E9,F50,F52,F601,F63,F7,F82 .
        # Las unidades de los textos: una sola para la app, la barra y el servicio.
        uv run --frozen python -B scripts/guarda-unidades.py
        # La edad de algo guardado, siempre con `reciente`: una marca del futuro no deja nada esperando.
        uv run --frozen python -B scripts/guarda-relojes.py
        # Los motores se llaman igual y son los mismos en el registro, en la app y en los README.
        uv run --frozen python -B scripts/guarda-motores.py
        # Un texto en español que llega a la persona sin inglés ni chino, en la app o en el servicio.
        interp=$(elegir_python) || falta_interprete codigo
        "$interp" -B App/scripts/guarda-idiomas.py
        exec "$interp" -B scripts/guarda-frases.py --autoprueba
        ;;
    *) uso ;;
esac
