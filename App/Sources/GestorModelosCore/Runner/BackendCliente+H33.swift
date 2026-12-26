//
//  BackendCliente+H33.swift — conservación firmada de generaciones efímeras.
//

import Foundation

extension BackendCliente {
    public func guardarGeneracionEfimera(jobId: String, huella: String,
                                         firma: DatosFirmaBrida) async throws -> EstadoGenerar {
        try await cambiarEstadoGeneracionEfimera(
            orden: .generarGuardar, jobId: jobId, huella: huella, firma: firma)
    }

    public func descartarGeneracionEfimera(jobId: String, huella: String,
                                           firma: DatosFirmaBrida) async throws -> EstadoGenerar {
        try await cambiarEstadoGeneracionEfimera(
            orden: .generarDescartar, jobId: jobId, huella: huella, firma: firma)
    }

    @concurrent
    private func cambiarEstadoGeneracionEfimera(orden: OrdenBackend, jobId: String,
                                                 huella: String,
                                                 firma: DatosFirmaBrida) async throws -> EstadoGenerar {
        guard jobId.range(of: "^[0-9a-f]{6,32}$", options: .regularExpression) != nil,
              !huella.isEmpty else { throw ErrorBackend.confirmacionInvalida }
        let datos = try JSONEncoder().encode(
            EntradaConfirmarGeneracionEfimera(jobId: jobId, huella: huella, firma: firma))
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: datos)
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        try respuesta.comprobarSalida()
        do {
            let estado = try JSONDecoder().decode(EstadoGenerar.self, from: respuesta.datos)
            if let error = sobre?.error, case let .fallo(codigo, mensaje) = error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            return estado
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
