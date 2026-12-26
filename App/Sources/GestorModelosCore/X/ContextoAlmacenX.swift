//
//  ContextoAlmacenX.swift — cuándo el proceso es la app real de Brida
//
//  El almacén de X de producción solo se resuelve en la app real e interactiva. Un proceso
//  de pruebas (XCTest o Swift Testing), una build de desarrollo o cualquier proceso con una
//  variable de prueba recibe un almacén derivado. La comprobación lee el proceso real: no
//  existe un parámetro que permita declararse producción.
//

import Foundation

public enum ContextoAlmacenX {
    /// Variables que declaran un proceso de prueba o una ejecución no interactiva. Reúne las
    /// señales de XCTest, Swift Testing y los ganchos de prueba de Brida. Se comparan sin
    /// distinguir mayúsculas.
    static let variablesDePrueba: Set<String> = [
        "XCTestConfigurationFilePath",
        "XCTestBundlePath",
        "XCTestSessionIdentifier",
        "XCInjectBundleInto",
        "SWIFT_TESTING",
        "SWIFT_TESTING_ENABLE_EXPERIMENTAL_FEATURES",
        "BRIDA_PRUEBAS",
        "BRIDA_X_MUESTRA",
        "BRIDA_CAPTURA_COMPARAR_JSON",
        "BRIDA_ALMACEN_AISLADO",
        "BRIDA_PROBAR_BARRA",
        "GESTOR_PRUEBA",
    ]

    private static let variablesDePruebaNormalizadas = Set(variablesDePrueba.map { $0.uppercased() })

    /// `true` si el proceso ejecuta pruebas (XCTest o Swift Testing) o lleva una variable de
    /// prueba. `incluirBundles` permite simular una entrada explícita sin mirar los bundles
    /// cargados; la resolución de producción siempre lo deja activo.
    public static func esProcesoDePrueba(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        rutaEjecutable: String = Bundle.main.executablePath ?? CommandLine.arguments.first ?? "",
        extensionBundle: String = Bundle.main.bundleURL.pathExtension,
        incluirBundles: Bool = true
    ) -> Bool {
        if entorno.keys.contains(where: esVariableDePrueba) { return true }
        if argumentos.contains(where: esArgumentoDePrueba) { return true }
        if extensionBundle.caseInsensitiveCompare("xctest") == .orderedSame { return true }
        let ruta = rutaEjecutable.lowercased()
        if ruta.contains(".xctest/") || ruta.contains("/gestormodelostests") { return true }
        guard incluirBundles else { return false }
        return Bundle.allBundles.contains { $0.bundlePath.hasSuffix(".xctest") }
    }

    /// `true` solo en la app real instalada e interactiva: bundle de producción, `.app`,
    /// fuera de XCTest y Swift Testing y sin ninguna variable de prueba.
    public static func esAppRealInteractiva(
        identificadorBundle: String? = Bundle.main.bundleIdentifier,
        extensionBundle: String = Bundle.main.bundleURL.pathExtension,
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        rutaEjecutable: String = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
    ) -> Bool {
        guard identificadorBundle == AlmacenWebX.bundleProduccion,
              extensionBundle.caseInsensitiveCompare("app") == .orderedSame
        else { return false }
        return !esProcesoDePrueba(
            argumentos: argumentos,
            entorno: entorno,
            rutaEjecutable: rutaEjecutable,
            extensionBundle: extensionBundle
        )
    }

    static func esVariableDePrueba(_ clave: String) -> Bool {
        let normalizada = clave.uppercased()
        guard !normalizada.isEmpty else { return false }
        if normalizada.hasPrefix("XCTEST") || normalizada.hasPrefix("XCINJECT") { return true }
        if normalizada.hasPrefix("SWIFT_TESTING") { return true }
        if normalizada.hasSuffix("_PRUEBA") || normalizada.hasSuffix("_PRUEBAS")
            || normalizada.contains("_PRUEBA_") {
            return true
        }
        return variablesDePruebaNormalizadas.contains(normalizada)
    }

    static func esArgumentoDePrueba(_ argumento: String) -> Bool {
        argumento.hasSuffix(".xctest")
            || argumento.contains("swiftpm-testing-helper")
            || argumento.contains("--testing-library")
    }
}
