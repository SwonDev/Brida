//
//  EstadoCompartidoEnSerie.swift — un solo cerrojo para las pruebas que dibujan interfaz
//

import Foundation
import Testing
@testable import GestorModelosCore
@testable import GestorModelos

/// Cerrojo único entre suites. Lo que leen las vistas y las acciones que SwiftUI
/// lanza fuera de la tarea de la prueba no puede ir tarea a tarea: estas suites
/// van en serie entre sí y dejan el estado compartido como estaba.
nonisolated final class CerrojoCompartidoPruebas: @unchecked Sendable {
    static let compartido = CerrojoCompartidoPruebas()

    private let bloqueo = NSLock()
    private var ocupado = false
    private var cola: [CheckedContinuation<Void, Never>] = []

    func tomar() async {
        await withCheckedContinuation { continuacion in
            bloqueo.lock()
            if ocupado {
                cola.append(continuacion)
                bloqueo.unlock()
            } else {
                ocupado = true
                bloqueo.unlock()
                continuacion.resume()
            }
        }
    }

    func soltar() {
        bloqueo.lock()
        if cola.isEmpty {
            ocupado = false
            bloqueo.unlock()
        } else {
            let siguiente = cola.removeFirst()
            bloqueo.unlock()
            siguiente.resume()
        }
    }
}

struct EstadoCompartidoEnSerie: TestTrait, SuiteTrait, TestScoping {
    /// Tiempo máximo una vez obtenido el cerrojo: un `.timeLimit` externo empieza a contar
    /// mientras la prueba espera su turno en la cola de suites en serie.
    let limite: Duration?

    init(limite: Duration? = nil) { self.limite = limite }

    var isRecursive: Bool { true }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        await CerrojoCompartidoPruebas.compartido.tomar()
        defer { CerrojoCompartidoPruebas.compartido.soltar() }
        do {
            if let limite {
                try await Self.conLimite(limite, performing: function)
            } else {
                try await function()
            }
        } catch {
            await MainActor.run { Self.restablecer() }
            throw error
        }
        await MainActor.run { Self.restablecer() }
    }

    private static func conLimite(
        _ limite: Duration,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        // El grupo espera a que termine la tarea hija antes de volver, así que el cierre no escapa del ámbito.
        try await withoutActuallyEscaping(function) { ejecutar in
            try await withThrowingTaskGroup(of: Bool.self) { grupo in
                grupo.addTask {
                    try await ejecutar()
                    return true
                }
                grupo.addTask {
                    try await Task.sleep(for: limite)
                    return false
                }
                let terminoPrimero = try await grupo.next() ?? true
                grupo.cancelAll()
                if !terminoPrimero {
                    Issue.record("Se agotó el tiempo de \(limite) una vez obtenido el turno de la prueba.")
                }
            }
        }
    }

    /// Devuelve a su valor de partida lo que una prueba de interfaz pudo cambiar.
    @MainActor
    private static func restablecer() {
        RegistroIdiomaActivo.compartido.restablecer()
        TemaActivo.compartido.tema = .brida
        MovimientoActivo.compartido.ajuste = .sistema
        MovimientoActivo.compartido.forzado = nil
        Estilo.tamanoActual = .estandar
        PreferenciasCivitai.compartidas.contenidoAdultos = false
        PreferenciasContenido.compartidas.difuminar = false
        RegistroEnviosA.compartido.cerrar()
        EstadoSoltarBrida.compartido.cerrar()
        PeticionDocumentosBrida.compartido.vaciar()
        PresentadorMenuBrida.compartido.cerrar(animar: false)
        PresentadorMenuBrida.compartido.mostrarEnPantalla = true
    }
}

extension Trait where Self == EstadoCompartidoEnSerie {
    static var estadoCompartidoEnSerie: Self { Self() }
    static func estadoCompartidoEnSerie(limite: Duration) -> Self { Self(limite: limite) }
}
