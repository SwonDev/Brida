//
//  BackendCliente+AceleracionAppleSilicon.swift — estado y acciones del complemento
//
//  Como en el control de servidores, el sobre con `error` se decodifica como dato:
//  una huella caducada o un runtime en marcha son respuestas válidas que la UI
//  muestra sin convertirlas en un fallo de transporte.
//

import Foundation

public protocol ClienteAceleracionAppleSilicon: Sendable {
    @concurrent
    func estadoAceleracionAppleSilicon() async throws -> RespuestaAceleracionAppleSilicon
    func prepararAceleracionAppleSilicon(_ accion: AccionAceleracionAppleSilicon,
                                         sinRed: Bool) async throws -> RespuestaPrepararAceleracionAppleSilicon
    func aplicarAceleracionAppleSilicon(_ entrada: EntradaAceleracionAppleSilicon) async throws
        -> RespuestaAplicarAceleracionAppleSilicon
}

extension BackendCliente: ClienteAceleracionAppleSilicon {
    public func estadoAceleracionAppleSilicon() async throws -> RespuestaAceleracionAppleSilicon {
        try await decodificarAceleracion(.aceleracionAppleSiliconEstado, jsonStdin: nil)
    }

    public func prepararAceleracionAppleSilicon(
        _ accion: AccionAceleracionAppleSilicon, sinRed: Bool
    ) async throws -> RespuestaPrepararAceleracionAppleSilicon {
        let entrada = EntradaAceleracionAppleSilicon(accion: accion, sinRed: sinRed)
        return try await decodificarAceleracion(
            .aceleracionAppleSiliconPreparar,
            jsonStdin: try JSONEncoder().encode(entrada))
    }

    public func aplicarAceleracionAppleSilicon(
        _ entrada: EntradaAceleracionAppleSilicon
    ) async throws -> RespuestaAplicarAceleracionAppleSilicon {
        try await decodificarAceleracion(
            .aceleracionAppleSiliconAplicar,
            jsonStdin: try JSONEncoder().encode(entrada))
    }

    @concurrent
    private func decodificarAceleracion<T: Decodable>(
        _ orden: OrdenBackend, jsonStdin: Data?
    ) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
