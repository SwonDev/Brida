//
//  GuardaSuitesAlmacenTests.swift — guardia: las suites de almacenamiento no resuelven el HOME real.
//
//  Una prueba guardia que falle si alguna de las tres suites (AlmacenBridaTests,
//  AlmacenBundlesPruebasTests y RenderAlmacenTests) resuelve una ruta bajo el HOME real o bajo
//  /Volumes.
//
//  La guardia escucha el CÓDIGO FUENTE de las suites, no su ejecución: en Swift, `NSHomeDirectory()` y
//  `homeDirectoryForCurrentUser` devuelven el HOME real aunque el proceso arranque con HOME aislado
//  (comprobado), así que una comprobación en runtime no distingue la casa real de la inyectada. El
//  escaneo lee la línea completa: un `//` dentro de comillas ya no esquiva la guardia; las tres suites no
//  tienen patrones prohibidos en comentarios ni literales. `BRIDA_GUARDA_HOME_RAIZ` sobreescribe el
//  directorio para ejercitar la guardia contra una copia mutada.
//

import Foundation
import Testing

/// Patrones de resolución del HOME real o de un volumen real. Una suite de almacenamiento no debe
/// contener ninguno en su código.
private let patronesProhibidos: [String] = [
    "NSHomeDirectory",
    "homeDirectoryForCurrentUser",
    "CuentaSistema.actual",
    "getpwuid(",
    ".applicationSupportDirectory",
    ".libraryDirectory",
    ".cachesDirectory",
    "/Volumes",
    "expandingTildeInPath",
    "NSHomeDirectoryForUser",
]

/// Las tres suites que la guardia protege.
private let suitesProtegidas = [
    "AlmacenBridaTests.swift",
    "AlmacenBundlesPruebasTests.swift",
    "RenderAlmacenTests.swift",
]

/// El directorio de las suites: el propio del archivo guardia (…/Tests/GestorModelosTests).
/// `BRIDA_GUARDA_HOME_RAIZ` lo sobreescribe para ejercitar la guardia contra una copia mutada.
private func directorioSuites() -> URL {
    if let override = ProcessInfo.processInfo.environment["BRIDA_GUARDA_HOME_RAIZ"], !override.isEmpty {
        return URL(fileURLWithPath: override, isDirectory: true)
    }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
}

/// Las líneas de `url` que usan un patrón prohibido. Se escanea la línea completa: las tres suites
/// no tienen patrones prohibidos en comentarios ni en literales, así que no recortar en `//` cierra
/// un hueco (un `//` dentro de comillas ya no esquiva el escaneo).
private func violaciones(en url: URL) throws -> [String] {
    let texto = try String(contentsOf: url, encoding: .utf8)
    var encontradas: [String] = []
    for (numero, linea) in texto.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let codigo = String(linea)
        for patron in patronesProhibidos where codigo.contains(patron) {
            encontradas.append("línea \(numero + 1) usa «\(patron)»")
        }
    }
    return encontradas
}

@Suite("Guardia: las suites de almacenamiento no resuelven el HOME real", .estadoDePruebaPropio)
struct GuardaSuitesAlmacenTests {

    @Test("Las tres suites reales no resuelven el HOME real ni /Volumes")
    func guardaLasSuitesReales() throws {
        let directorio = directorioSuites()
        for nombre in suitesProtegidas {
            let url = directorio.appendingPathComponent(nombre)
            try #require(FileManager.default.fileExists(atPath: url.path),
                         "no está la suite \(nombre) en \(directorio.path)")
            let problemas = try violaciones(en: url)
            #expect(problemas.isEmpty, "\(nombre): \(problemas.joined(separator: " · "))")
        }
    }

    @Test("La guardia detecta el HOME real y /Volumes inyectados en una suite, y deja pasar una limpia")
    func detectaMutaciones() throws {
        let carpeta = try casaTemporal("guarda-mutacion")
        defer { limpiarCasas(carpeta) }
        // Control limpio: sin patrones prohibidos la guardia no encuentra nada.
        let limpia = carpeta.appendingPathComponent("control-limpio.swift")
        try "let ruta = casaTemporal(\"casa\")\n// comentario de control, sin patrones prohibidos\n"
            .write(to: limpia, atomically: true, encoding: .utf8)
        let violacionesLimpias = try violaciones(en: limpia)
        #expect(violacionesLimpias.isEmpty)

        // Cada patrón prohibido inyectado en código se detecta.
        for (indice, patron) in patronesProhibidos.enumerated() {
            let mutada = carpeta.appendingPathComponent("mutada-\(indice).swift")
            try "let valor = \"\(patron)\"\n".write(to: mutada, atomically: true, encoding: .utf8)
            let violacionesMutada = try violaciones(en: mutada)
            #expect(!violacionesMutada.isEmpty, "«\(patron)» no se detectó")
        }

        // Un «//» dentro de comillas ya no esquiva el escaneo de la línea completa.
        let g1 = carpeta.appendingPathComponent("g1-comillas.swift")
        try "let trampa = \"//\"; let casaRealMutada = NSHomeDirectory()\n"
            .write(to: g1, atomically: true, encoding: .utf8)
        let violacionesG1 = try violaciones(en: g1)
        #expect(!violacionesG1.isEmpty, "G-1 (// dentro de comillas) no se detectó")

        // expandingTildeInPath se detecta.
        let g2 = carpeta.appendingPathComponent("g2-tilde.swift")
        try "let casaRealMutada = (\"~\" as NSString).expandingTildeInPath\n"
            .write(to: g2, atomically: true, encoding: .utf8)
        let violacionesG2 = try violaciones(en: g2)
        #expect(!violacionesG2.isEmpty, "G-2 (expandingTildeInPath) no se detectó")
    }
}
