# Intérprete del control cuando el backend se ejecuta desde el repositorio, sin la app empaquetada.
# `python-control` lo carga y empaquetar.sh no lo incluye. BRIDA_PYTHON_DESARROLLO elige otro.
brida_python=${BRIDA_PYTHON_DESARROLLO:-}
for brida_candidato in python3.15 python3.14 python3.13 python3.12; do
    [ -z "$brida_python" ] || break
    brida_python=$(PATH="${PATH:-/usr/bin:/bin}:/opt/homebrew/bin:/usr/local/bin" command -v "$brida_candidato") || brida_python=
done
if [ -z "$brida_python" ]; then
    echo "Brida: ejecutar el backend desde el repositorio necesita Python 3.12 o posterior." >&2
    exit 127
fi
