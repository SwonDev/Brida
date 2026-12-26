//
//  BackendCliente+Agentes.swift — tareas en segundo plano de Brida
//
//  Un fallo de launchd llega dentro de la respuesta y se pinta: por eso se descodifica
//  la salida aunque el código de salida sea distinto de cero.
//

import Foundation

extension BackendCliente {
    public func estadoAgentes() async throws -> RespuestaAgentesBrida { try await agentes(.agentesEstado) }

    /// Registra las que falten y pone al día las instaladas. Repetirla no tiene efecto.
    public func asegurarAgentes() async throws -> RespuestaAgentesBrida { try await agentes(.agentesAsegurar) }

    public func activarAgentes() async throws -> RespuestaAgentesBrida { try await agentes(.agentesActivar) }

    /// Con un modelo respondiendo no quita nada y contesta `enUso`, salvo que la persona ya lo haya confirmado.
    public func retirarAgentes(confirmado: Bool = false) async throws -> RespuestaAgentesBrida {
        try await agentes(confirmado ? .agentesRetirarConfirmado : .agentesRetirar)
    }

    /// Quita también los servicios de cada modelo, para borrar Brida sin dejar nada en marcha.
    public func desinstalarAgentes(confirmado: Bool = false) async throws -> RespuestaAgentesBrida {
        try await agentes(confirmado ? .agentesDesinstalarConfirmado : .agentesDesinstalar)
    }

    @concurrent
    private func agentes(_ orden: OrdenBackend) async throws -> RespuestaAgentesBrida {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        do {
            return try JSONDecoder().decode(RespuestaAgentesBrida.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
