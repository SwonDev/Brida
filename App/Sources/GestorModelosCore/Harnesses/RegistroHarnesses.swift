//
//  RegistroHarnesses.swift — fallos de los perfiles de harness que no se enseñan pero tampoco se callan
//

import Foundation
import OSLog

enum RegistroHarnesses {
    private static let registro = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Brida", category: "harnesses")

    static func anotar(_ paso: String, _ error: any Error) {
        registro.error("No se pudo \(paso, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    /// Para limpiar o volver atrás cuando ya hay un resultado, o un error más útil, que contar a la persona.
    static func intentar(_ paso: String, _ trabajo: () throws -> Void) {
        do { try trabajo() } catch { anotar(paso, error) }
    }
}
