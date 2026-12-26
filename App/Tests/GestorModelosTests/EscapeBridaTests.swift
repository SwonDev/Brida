// portabilidad: fixture sintético — identificadores inventados para Escape
import Foundation
import Testing
@testable import GestorModelos

@MainActor
@Suite("Escape de Brida", .estadoCompartidoEnSerie)
struct EscapeBridaTests {
    @Test("Cancela lo más reciente primero, consume solo si algo se cancela y deja de llamar cuando funciona")
    func orden() {
        let escape = EscapeBrida()
        var llamadas: [String] = []
        let a = UUID(), b = UUID()
        escape.registrar(a) { llamadas.append("a"); return false }
        escape.registrar(b) { llamadas.append("b"); return true }
        #expect(escape.cancelar())
        #expect(llamadas == ["b"])
        escape.retirar(b)
        #expect(!escape.cancelar())
        #expect(llamadas == ["b", "a"])
        escape.registrar(a) { llamadas.append("a2"); return true }
        #expect(escape.cancelar())
        #expect(llamadas == ["b", "a", "a2"])
    }
}
