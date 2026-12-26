//
//  BackendCliente+Manifiesto.swift — exportación del inventario real
//

import Foundation

extension BackendCliente {
    /// Lee hashes, revisiones y archivos desde el contrato del backend. No
    /// deduce la procedencia a partir del motor elegido ni del nombre local.
    @concurrent
    public func inventarioManifiesto() async throws -> RespuestaInventarioManifiesto {
        let respuesta = try await ejecutor.ejecutar(.inventarioManifiesto, jsonStdin: nil)
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(RespuestaInventarioManifiesto.self, from: respuesta.datos)
            if case let .fallo(codigo, mensaje) = valor.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
