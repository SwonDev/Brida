//
//  ReduccionMovimientoTests.swift — reducir movimiento sin animación de
//  inspector ni de rejilla, y fondo congelado. La regla es pura; el resto son
//  comprobaciones del código que aplica la regla.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Reducción de movimiento (sistema o captura)", .estadoDePruebaPropio)
struct ReduccionMovimientoTests {

    private func fuente(_ relativa: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    @Test("Una captura fija el movimiento; sin pedirlo, manda el ajuste")
    func capturaFija() {
        #expect(ReduccionMovimientoBrida.pedida(en: ["app"]) == nil)
        #expect(ReduccionMovimientoBrida.pedida(en: ["app", "--reducir-movimiento=1"]) == true)
        #expect(ReduccionMovimientoBrida.pedida(en: ["app", "--seccion=inicio", "--movimiento=reducido"]) == true)
        #expect(ReduccionMovimientoBrida.pedida(en: ["app", "--seccion=inicio", "--movimiento=completo"]) == false)
        // Fuera de una captura no se puede saltar el ajuste de la persona.
        #expect(ReduccionMovimientoBrida.pedida(en: ["app", "--movimiento=completo"]) == nil)
    }

    @Test("Con el movimiento reducido, el inspector aparece fundiéndose y sin desplazarse")
    func inspectorSinAnimacion() throws {
        let codigo = try fuente("Visual/InspectorAdaptativo.swift")
        #expect(codigo.contains(".transition(reducirMovimiento ? .opacity"))
        #expect(codigo.contains("reducir: reducirMovimiento), value: abierto)"))
    }

    @Test("El fondo animado se congela cuando se reduce el movimiento")
    func fondoCongelado() throws {
        let codigo = try fuente("Visual/FondoBrida.swift")
        #expect(codigo.contains("!reducirMovimiento"))
    }

    @Test("La muestra de vídeo respeta Reducir movimiento al fundir el vídeo")
    func muestraVideoSinFundidoForzado() throws {
        let codigo = try fuente("Visual/CargadorImagenesVideo.swift")
        #expect(codigo.contains("MovimientoBrida.fundido(.rapido, reducir: reducirMovimiento)"))
        #expect(!codigo.contains("reducir: false"))
    }
}
