//
//  BackendCliente+Autoaprovision.swift — disparar y observar la revisión automática
//

import Foundation

extension BackendCliente {
    public func dispararAutoaprovision(_ motivo: MotivoAutoaprovision, ventana: String,
                                       ocioso: Bool) async throws -> RespuestaAutoaprovision {
        try await autoaprovision(.autoaprovisionDisparar(motivo: motivo, ventana: ventana, ocioso: ocioso))
    }

    /// Vuelve en cuanto hay una publicación posterior a `desde`; el backend acota la espera.
    public func observarAutoaprovision(desde: Int) async throws -> RespuestaAutoaprovision {
        try await autoaprovision(.autoaprovisionObservar(desde: desde))
    }

    /// El sobre de error sale con código 1: se decodifica antes de juzgar, para conservar su motivo.
    @concurrent
    private func autoaprovision(_ orden: OrdenBackend) async throws -> RespuestaAutoaprovision {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        let valor: RespuestaAutoaprovision
        do {
            valor = try JSONDecoder().decode(RespuestaAutoaprovision.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
        if case let .fallo(codigo, mensaje) = valor.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }
}
