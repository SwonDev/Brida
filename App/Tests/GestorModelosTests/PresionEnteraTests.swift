import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Presión de memoria entera", .estadoDePruebaPropio)
struct PresionEnteraTests {
    private func memoria(_ presion: String) throws -> MemoriaCapacidad {
        let json = "{\"total_gib\":128,\"presion\":\(presion),\"reservas\":{\"sistema_gib\":8,\"generacion\":{}}}"
        return try JSONDecoder().decode(MemoriaCapacidad.self, from: Data(json.utf8))
    }

    @Test("el entero de macOS se decodifica y se traduce")
    func entero() throws {
        #expect(try memoria("1").presion == "normal")
        #expect(try memoria("4").presion == "critical")
    }

    @Test("el texto antiguo sigue valiendo")
    func texto() throws {
        #expect(try memoria("\"warning\"").presion == "warning")
    }
}
