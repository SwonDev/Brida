//
//  BackendCliente+ControlMac.swift — lo que la app hace con el control del Mac: mirarlo, instalarlo y pararlo
//
//  Abrir una sesión y actuar en ella solo lo hace el Asistente, por su catálogo de operaciones.
//

import Foundation

/// Protocolo para probar el almacén sin procesos.
public protocol ClienteControlMac: Sendable {
    @concurrent
    func estadoControlMac() async throws -> EstadoControlMac
    func instalarControlMac() async throws -> EstadoControlMac
    func cerrarControlMac() async throws
}

extension BackendCliente: ClienteControlMac {
    public func estadoControlMac() async throws -> EstadoControlMac {
        try await estadoControlMac(.macControlEstado)
    }

    public func instalarControlMac() async throws -> EstadoControlMac {
        try await estadoControlMac(.macControlInstalar)
    }

    public func cerrarControlMac() async throws {
        _ = try await ejecutor.ejecutar(.macControlCerrar, jsonStdin: nil)
    }

    @concurrent
    private func estadoControlMac(_ orden: OrdenBackend) async throws -> EstadoControlMac {
        let datos = try await ejecutor.ejecutar(orden, jsonStdin: nil).datos
        do {
            return try JSONDecoder().decode(EstadoControlMac.self, from: datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
