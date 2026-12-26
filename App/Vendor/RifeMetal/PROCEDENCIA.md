# Procedencia de RifeMetal

Copia del paquete RifeMetal dentro del repositorio. Aporta la interpolación de fotogramas
2×/4× de «Suavizar movimiento». Va incluida para que la app compile siempre igual, sin red
y sin parches fuera del repositorio.

## Origen

| Dato | Valor |
|---|---|
| Repositorio | `https://github.com/cinemore/rife-metal.git` |
| Revisión fijada | `ac6408022eb6bc1a53181f5b2716a9f5ded507c2` (tag `v0.1.8`) |
| Última versión publicada | `v0.1.8`, comprobado el 22-12-2026 |
| Licencia del código | Apache-2.0 (`LICENSE` en esta carpeta) |
| Pesos | `Sources/RifeMetal/Resources/rife-v4.25.rmw`, 11.347.088 bytes |
| Licencia de los pesos | Practical-RIFE v4.25, MIT, © 2021 hzwer |
| SHA-256 de los pesos | `ef29a643a76a9202600458a23dddce16919337ef01743d0fbe817684ec990f74` |

La atribución completa (Apache-2.0 + MIT de los pesos) viaja además dentro de la
app, en `Sources/GestorModelosCore/Resources/Atribuciones-RifeMetal.txt`, y en el
`NOTICE` de la raíz.

## Qué se copió y qué no

Se copió el paquete tal cual en esa revisión, salvo tres omisiones deliberadas,
porque la app solo enlaza la biblioteca y no necesita nada de lo demás:

- `.git/` y `.github/`: no aportan al producto.
- `Sources/rife-metal-cli/` y `Tests/`: el ejecutable de línea de comandos y sus
  pruebas. Omitirlos elimina además la única dependencia transitiva del original,
  `apple/swift-argument-parser`, que solo usaba ese ejecutable. Así
  RifeMetal no añade ningún paquete remoto.
- `tools/` y `README-zh.md`: utilidades de entrenamiento y la traducción del
  README; no intervienen en la compilación.

`Package.resolved` también se omitió: sin dependencias remotas no hace falta, y
dejar uno obsoleto confundiría.

## Parche aplicado

Un solo cambio funcional sobre el original, en
`Plugins/CompileMetalShaders/plugin.swift`:

- **Antes**: el plugin descubría los shaders con
  `FileManager.default.contentsOfDirectory(atPath: shadersDir.string)`. Con un volumen
  de red montado, esa llamada puede quedarse bloqueada en `FSMountPrepare` y `swift build`
  no llega a compilar nada.
- **Ahora**: la lista de shaders es fija (`BackwardWarp.metal`, el único que trae
  el paquete) y se comprueba con `fileExists`, que no enumera ningún directorio.
  Si una revisión posterior añadiera otro `.metal`, se añade a esa lista; el
  comportamiento de compilación es el mismo (compila cada shader a `.air` y los
  enlaza en `default.metallib` bajo `pluginWorkDirectory`).

El plugin sigue sin tocar la red, sin ejecutar scripts del repositorio y con sus
únicas salidas bajo `pluginWorkDirectory`; su única ejecución externa es
`/usr/bin/xcrun --find metal|metallib` y las dos herramientas del toolchain.

En `Package.swift` se quitaron además el producto ejecutable `rife-metal`, el
`executableTarget` del CLI, el `testTarget` y el bloque `dependencies:`
(swift-argument-parser). La biblioteca, sus objetivos y el plugin de shaders
quedan idénticos al original.

## Cómo actualizar

1. Trae la nueva revisión del repositorio original.
2. Copia de nuevo los archivos listados arriba (sin `.git`, `.github`,
   `rife-metal-cli`, `Tests`, `tools`).
3. Reaplica el parche del plugin (lista fija de shaders, `fileExists`) si el
   original no lo ha corregido ya.
4. Actualiza esta tabla (revisión, SHA-256 de los pesos) y el `NOTICE` si cambia
   la licencia.
