// swift-tools-version: 5.10
import PackageDescription

// Copia de RifeMetal 0.1.8 (cinemore/rife-metal, revisión ac64080).
// Cambios de Brida respecto del original, todos locales:
//  - Sin el ejecutable `rife-metal-cli` ni sus pruebas: la app solo enlaza la
//    biblioteca. Así desaparece la dependencia remota de swift-argument-parser
//    y la compilación no necesita red.
//  - `CompileMetalShaders` usa una lista fija de shaders en vez de enumerar el
//    directorio, que puede bloquearse con un volumen de red montado.
// El origen, el commit y el parche están en `PROCEDENCIA.md`.
let package = Package(
    name: "RifeMetal",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(name: "RifeMetal", targets: ["RifeMetal", "RifeMetalCore"]),
    ],
    targets: [
        .target(
            name: "RifeMetal",
            dependencies: ["RifeMetalCore"],
            resources: [.copy("Resources/rife-v4.25.rmw")]
        ),
        .target(
            name: "RifeMetalCore",
            exclude: ["Shaders"],
            plugins: [.plugin(name: "CompileMetalShaders")]
        ),
        .plugin(
            name: "CompileMetalShaders",
            capability: .buildTool()
        ),
    ]
)
