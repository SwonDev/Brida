// swift-tools-version: 6.4
import Foundation
import PackageDescription

// Los bundles de pruebas se firman localmente, sin notarización. No pueden
// registrarse en Atajos como bundles validados; empaquetar.sh activa esta marca
// solo para las copias aisladas. La app de producción conserva App Shortcuts.
let esBundleDePruebas = ProcessInfo.processInfo.environment["BRIDA_PRUEBAS"] == "1"
let ajustesPruebas: [SwiftSetting] = esBundleDePruebas ? [.define("BRIDA_PRUEBAS")] : []
// La build de producto activa BRIDA_SIN_CAPTURAS (empaquetar.sh): las semillas de
// capturas no se compilan y sus recursos no viajan en la app pública. `swift test` y
// las copias de captura no la activan y conservan todo.
let buildSinCapturas = ProcessInfo.processInfo.environment["BRIDA_SIN_CAPTURAS"] == "1"
let sinCapturas: [SwiftSetting] = buildSinCapturas ? [.define("BRIDA_SIN_CAPTURAS")] : []
// La ventana que abre cualquier programa en el terminal es para probar el motor. En el producto, otro proceso podría usarla
// para lanzar lo que quisiera desde Brida; una app firmada de prueba la pide con BRIDA_TERMINAL_INTERNO=1.
let conTerminalInterno = !buildSinCapturas || ProcessInfo.processInfo.environment["BRIDA_TERMINAL_INTERNO"] == "1"
let terminalInterno: [SwiftSetting] = conTerminalInterno ? [.define("BRIDA_TERMINAL_INTERNO")] : []
let demoCapturas: [String] = buildSinCapturas ? [
    "Resources/CapturasFichas", "Resources/CapturasCapacidad", "Resources/CapturasEstudio",
    "Resources/CapturasPlanes", "Resources/CapturasRecursos",
    "Resources/idol_camara.json", "Resources/idol_muestra.ply", "Resources/idol_muestra.png",
    "Resources/malla_muestra.glb", "Resources/voz_muestra.wav",
] : []

let package = Package(
    name: "GestorModelos",
    defaultLocalization: "es",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "GestorModelos", targets: ["GestorModelos"]),
        .executable(name: "BridaBarra", targets: ["BridaBarra"]),
    ],
    dependencies: [
        .package(url: "https://github.com/warrenm/GLTFKit2.git", exact: "0.5.17"),
        // Interpolación de fotogramas 2×/4×. Va dentro del repositorio, sin dependencias
        // remotas; origen, revisión y cambios en `Vendor/RifeMetal/PROCEDENCIA.md`.
        .package(path: "Vendor/RifeMetal"),
    ],
    targets: [
        .target(
            name: "GestorModelosCore",
            dependencies: [.product(name: "RifeMetal", package: "RifeMetal")],
            path: "Sources/GestorModelosCore",
            resources: [.process("Resources")],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency=complete"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        // El terminal. El motor (`backend/terminal`) no se enlaza: se carga al abrir el primero, y la app funciona sin él.
        .target(name: "CBridaTerminal", path: "Sources/CBridaTerminal"),
        .target(
            name: "MotorTerminal",
            dependencies: ["CBridaTerminal", "GestorModelosCore"],
            path: "Sources/MotorTerminal",
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency=complete"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        .target(
            name: "SeguridadLlaveroBrida",
            path: "Sources/SeguridadLlaveroBrida",
            linkerSettings: [.linkedFramework("Security")]
        ),
        .target(
            name: "BarraBrida",
            dependencies: ["GestorModelosCore"],
            path: "BarraBrida/Sources/BarraBrida",
            resources: [.process("Resources")],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency=complete"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        .executableTarget(
            name: "BridaBarra",
            dependencies: ["BarraBrida", "GestorModelosCore"],
            path: "BarraBrida/Sources/BridaBarra",
            resources: [.process("Resources")],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency=complete"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .defaultIsolation(MainActor.self),
            ]
        ),
        .executableTarget(
            name: "GestorModelos",
            dependencies: [
                "GestorModelosCore",
                "BarraBrida",
                "MotorTerminal",
                "SeguridadLlaveroBrida",
                .product(name: "GLTFKit2", package: "GLTFKit2"),
            ],
            path: "Sources/GestorModelos",
            exclude: demoCapturas,
            resources: [.process("Resources")],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency=complete"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .defaultIsolation(MainActor.self),
            ] + ajustesPruebas + sinCapturas + terminalInterno,
            linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("Security")]
        ),
        // Entorno privado para que `swift test` nunca use el estado real de la persona.
        .target(
            name: "AislamientoPruebas",
            path: "Tests/AislamientoPruebas"
        ),
        // Recorre lo que se puede pulsar y lo que VoiceOver encuentra; lo comparten las pruebas de la app y las de la barra.
        .target(
            name: "ArbolPulsable",
            path: "Tests/ArbolPulsable"
        ),
        .testTarget(
            name: "BridaBarraTests",
            dependencies: ["BarraBrida", "GestorModelosCore", "AislamientoPruebas", "ArbolPulsable"],
            path: "BarraBrida/Tests/BridaBarraTests",
            resources: [.process("Fixtures")],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency=complete"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        .testTarget(
            name: "GestorModelosTests",
            dependencies: ["GestorModelosCore", "GestorModelos", "MotorTerminal", "CBridaTerminal", "SeguridadLlaveroBrida", "AislamientoPruebas", "ArbolPulsable"],
            path: "Tests/GestorModelosTests",
            // La lista blanca de `try?` se lee por ruta desde la prueba, no como recurso.
            exclude: ["try-whitelist.json"],
            resources: [.process("Fixtures"), .process("Recursos")],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency=complete"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .defaultIsolation(MainActor.self),
            ] + ajustesPruebas,
            // La prueba de lectura sin bloqueo abre SQLite directamente.
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
