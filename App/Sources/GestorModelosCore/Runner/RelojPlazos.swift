//
//  RelojPlazos.swift — reloj inyectable para plazos del runner
//
//  Permite sustituir `Task.sleep` por un reloj controlado en pruebas:
//  la carrera de terminación se dispara de forma explícita, sin depender
//  de cuándo se programe la tarea de test bajo carga de la suite completa.
//

import Foundation

public protocol RelojPlazos: Sendable {
    func esperar(_ duracion: Duration) async throws
}

public struct RelojSistema: RelojPlazos {
    public init() {}
    public func esperar(_ duracion: Duration) async throws {
        try await Task.sleep(for: duracion)
    }
}

/// Reloj de pruebas: `esperar` queda suspendido hasta `disparar()`.
public actor RelojManual: RelojPlazos {
    private var pendientes: [CheckedContinuation<Void, Error>] = []
    private var disparado = false

    public init() {}

    public func esperar(_ duracion: Duration) async throws {
        if disparado { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuacion in
                pendientes.append(continuacion)
            }
        } onCancel: {
            Task { await self.cancelarPendientes() }
        }
    }

    /// Dispara todos los plazos suspendidos (éxito).
    public func disparar() {
        disparado = true
        let lista = pendientes
        pendientes.removeAll()
        for continuacion in lista { continuacion.resume() }
    }

    private func cancelarPendientes() {
        let lista = pendientes
        pendientes.removeAll()
        for continuacion in lista { continuacion.resume(throwing: CancellationError()) }
    }
}
