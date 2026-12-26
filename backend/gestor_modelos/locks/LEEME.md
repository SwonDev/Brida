# Lock de IDOL-SDK para macOS arm64

`idol-sdk-macos-arm64.lock` fija con hashes el entorno con el que se midió IDOL en MPS
(torch 2.15.0, torchvision 0.29.2, transformers 5.27.0, diffusers 0.43.0 y sus transitivas):
56 paquetes y 1048 hashes. `idol-sdk-macos-arm64.in` es su entrada, generada desde el entorno
medido (sin `idol` ni `setuptools`).

## Instalar sin red

    uv pip install --require-hashes --only-binary :all: --offline \
        -r idol-sdk-macos-arm64.lock

El paquete `idol` no entra en el lock: se instala desde el commit del registro con `--no-deps`,
porque el motor se ejecuta desde su árbol de código, no desde PyPI.

## Regenerar

Con Python 3.12 y macOS arm64, tras cambiar las versiones de `origen.requisitos_lista` del
registro (`motores.json`), y con la entrada actualizada:

    uv pip compile idol-sdk-macos-arm64.in --generate-hashes --python-version 3.12 \
        -o idol-sdk-macos-arm64.lock

Comprobar los avisos de las versiones resultantes con OSV (`https://api.osv.dev/v1/querybatch`)
antes de dar el lock por bueno: el lock de este commit tiene 0 avisos.

## Plataforma

La rueda de torch 2.15.0 es `macosx_14_0_arm64`: exige macOS 14 o superior. El lock fija esa
arquitectura; para otra plataforma hace falta su propio lock con el mismo procedimiento.
