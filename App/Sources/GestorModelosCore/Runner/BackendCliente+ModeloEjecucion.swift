//
//  BackendCliente+ModeloEjecucion.swift — ejecutar modelos que no tienen un motor propio
//
//  Las respuestas se decodifican aunque traigan `error`: qué hacer con él lo decide `AlmacenEjecucionModelo`.
//

import Foundation

/// Lo que la app necesita para ejecutar un modelo. Protocolo para probar el almacén sin procesos.
public protocol ClienteEjecucionModelo: Sendable {
    @concurrent
    func verModelo(_ repo: String) async throws -> RespuestaModeloEjecutable
    func iniciarEjecucion(_ peticion: PeticionEjecucionModelo) async throws -> RespuestaTrabajoModelo
    func estadoEjecucion(_ id: String) async throws -> RespuestaTrabajoModelo
    func cancelarEjecucion(_ id: String) async throws -> RespuestaTrabajoModelo
    func autorizarCodigo(_ peticion: PeticionAutorizarCodigo) async throws -> RespuestaModeloEjecutable
    func revocarCodigo(_ repo: String) async throws -> RespuestaModeloEjecutable
}

extension BackendCliente: ClienteEjecucionModelo {
    public func modelosEjecutables() async throws -> RespuestaModelosEjecutables {
        try await respuesta(.modeloEjecucionListar)
    }

    public func verModelo(_ repo: String) async throws -> RespuestaModeloEjecutable {
        try await respuesta(.modeloEjecucionVer, entrada: ["repo": repo])
    }

    public func iniciarEjecucion(_ peticion: PeticionEjecucionModelo) async throws -> RespuestaTrabajoModelo {
        try await respuesta(.modeloEjecucionIniciar, entrada: peticion)
    }

    public func estadoEjecucion(_ id: String) async throws -> RespuestaTrabajoModelo {
        try await respuesta(.modeloEjecucionEstado(id))
    }

    public func cancelarEjecucion(_ id: String) async throws -> RespuestaTrabajoModelo {
        try await respuesta(.modeloEjecucionCancelar(id))
    }

    public func autorizarCodigo(_ peticion: PeticionAutorizarCodigo) async throws -> RespuestaModeloEjecutable {
        try await respuesta(.modeloEjecucionAutorizar, entrada: peticion)
    }

    public func revocarCodigo(_ repo: String) async throws -> RespuestaModeloEjecutable {
        try await respuesta(.modeloEjecucionRevocar, entrada: ["repo": repo])
    }

    @concurrent
    private func respuesta<T: Decodable>(_ orden: OrdenBackend,
                                         entrada: (any Encodable & Sendable)? = nil) async throws -> T {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let cuerpo = try entrada.map { try codificador.encode($0) }
        let datos = try await ejecutor.ejecutar(orden, jsonStdin: cuerpo).datos
        do {
            return try JSONDecoder().decode(T.self, from: datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
