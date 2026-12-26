//
//  EstadoDePruebaPropio.swift — cada prueba que cambia lo compartido tiene el suyo
//

import AppKit
import Testing
@testable import GestorModelosCore
@testable import GestorModelos

/// Da a cada prueba su propio idioma activo, tema, tamaño de texto y almacenes
/// compartidos, para que cambiarlos no altere a las pruebas que corren a la vez.
struct EstadoDePruebaPropio: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        let (estado, movimiento) = await MainActor.run { (EstadoDePrueba(), MovimientoActivo(sistemaReduce: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) }
        try await RegistroIdiomaActivo.$compartido.withValue(RegistroIdiomaActivo()) {
            try await EstadoPorTarea.$dePrueba.withValue(estado) {
                try await MovimientoActivo.$dePrueba.withValue(movimiento) {
                    try await function()
                }
            }
        }
    }
}

extension Trait where Self == EstadoDePruebaPropio {
    static var estadoDePruebaPropio: Self { Self() }
}
