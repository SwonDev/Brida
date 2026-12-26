# Conjuntos probados de dependencias

Un archivo por motor de Python que resuelve sus dependencias al instalarse: `paquete==versión`, para Python 3.12 en macOS
arm64. Lo declara `origen.conjunto` en `motores.json`.

No es un límite. `uv pip compile` parte de estas versiones y solo mueve las que pida una versión nueva del motor o las que
tengan un aviso de seguridad. Así una versión mayor recién publicada de una dependencia no entra sin que nadie la haya
probado. Cuando un motor hace su trabajo en un Mac, manda su propio `requisitos.lock`.

## Regenerar

    uv pip compile requisitos.in --only-binary :all: --python-version 3.12 --no-header --no-annotate -o <motor>.lock

Con el conjunto anterior en `<motor>.lock`, uv lo conserva; `--upgrade` lo pone al día. Antes de guardarlo hay que instalarlo
en un entorno aparte y pasar `oficio_ejecutor.py` con su Python (`{"hacer": "carga", "muestra": "…/muestras/tokenizador"}`).

`seed-vc` no tiene conjunto porque está bloqueado por seguridad, y `atomic` tampoco: su lista ya fija cada versión.
