//
//  EstadoDePrueba.swift — cómo se aísla cada suite de la barra
//
//  Los mismos dos rasgos que en la app: el idioma y el movimiento propios de cada prueba o, si dibuja vistas, en serie con
//  las demás que dibujan. `GuardiaEstadoCompartidoTests` exige uno de los dos.
//

import AppKit
import Foundation
import Testing
@testable import BarraBrida
@testable import GestorModelosCore

/// Su propio idioma y su propio movimiento: las capturas los cambian en todo el proceso mientras corren las demás.
struct EstadoDePruebaPropio: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing prueba: @concurrent @Sendable () async throws -> Void) async throws {
        let movimiento = await MainActor.run { MovimientoActivo(sistemaReduce: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }
        try await RegistroIdiomaActivo.$compartido.withValue(RegistroIdiomaActivo()) {
            try await MovimientoActivo.$dePrueba.withValue(movimiento) { try await prueba() }
        }
    }
}

/// De una en una con las demás que dibujan: SwiftUI lee el idioma y el estilo fuera de la tarea de la prueba y no se le puede dar uno propio.
struct EstadoCompartidoEnSerie: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing prueba: @concurrent @Sendable () async throws -> Void) async throws {
        await TurnoDeDibujo.compartido.tomar()
        let resultado: Result<Void, any Error>
        do { resultado = .success(try await prueba()) } catch { resultado = .failure(error) }
        await MainActor.run {
            RegistroIdiomaActivo.compartido.restablecer()
            MovimientoActivo.compartido.ajuste = .sistema
            MovimientoActivo.compartido.forzado = nil
            AspectoBarra.compartido.aplicar(AspectoBrida(tema: .deFabrica))
        }
        await TurnoDeDibujo.compartido.soltar()
        try resultado.get()
    }
}

private actor TurnoDeDibujo {
    static let compartido = TurnoDeDibujo()
    private var ocupado = false
    private var cola: [CheckedContinuation<Void, Never>] = []

    func tomar() async {
        guard ocupado else { return ocupado = true }
        await withCheckedContinuation { cola.append($0) }
    }

    /// Pasa el turno sin soltarlo, para que nadie se cuele entre medias.
    func soltar() {
        if cola.isEmpty { ocupado = false } else { cola.removeFirst().resume() }
    }
}

extension Trait where Self == EstadoDePruebaPropio {
    static var estadoDePruebaPropio: Self { Self() }
}

extension Trait where Self == EstadoCompartidoEnSerie {
    static var estadoCompartidoEnSerie: Self { Self() }
}
