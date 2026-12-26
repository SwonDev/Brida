//
//  BackendCliente+Piezas.swift — herramientas que faltan en este Mac
//

import Foundation

extension BackendCliente {
    public func piezasBase() async throws -> RespuestaPiezasBase { try await pieza(.basePiezas) }

    /// Un fallo de red o de comprobación llega dentro de la respuesta, con su texto.
    public func instalarPieza(_ id: String) async throws -> RespuestaInstalarPieza {
        try await pieza(.baseInstalar(pieza: id))
    }

    /// Lo que hace falta antes de abrir un programa. Como al instalar, el fallo llega dentro.
    public func prepararPieza(_ id: String) async throws -> RespuestaInstalarPieza {
        try await pieza(.basePreparar(pieza: id))
    }

    @concurrent
    private func pieza<R: Decodable>(_ orden: OrdenBackend) async throws -> R {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        do {
            return try JSONDecoder().decode(R.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
