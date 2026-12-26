//
//  BackendCliente+BusquedaYUso.swift — costura Swift de `busqueda_semantica` y `uso`
//  sobre el Runner
//
//  Lecturas sin red directa. Las dos mutaciones exigen confirmación ligada al
//  objetivo y a los valores visibles: sin ella la orden no llega al ejecutor.
//  Prometheus solo exporta a archivo.
//

import Foundation

extension BackendCliente {
    /// La consulta viaja por stdin acotado, nunca por argv.
    public func buscarSemantico(
        consulta: String, ambitos: [String], limite: Int, filtros: FiltrosFacetas? = nil,
        directorioConversaciones: String? = nil
    ) async throws -> RespuestaBusquedaSemantica {
        let entrada = EntradaBusquedaSemantica(consulta: consulta, ambitos: ambitos, limite: limite,
                                               filtros: filtros,
                                               directorioConversaciones: directorioConversaciones)
        return try await decodificarB12(.buscarSemantico, jsonStdin: try JSONEncoder().encode(entrada))
    }

    /// Leer retención nunca cambia un ajuste.
    public func retencion() async throws -> RespuestaRetencion { try await decodificarB12(.retencion) }
    public func estadoPrometheus() async throws -> RespuestaPrometheus { try await decodificarB12(.prometheusEstado) }

    /// Solo `prometheus archivo on|off`; la app no emite `http` ni abre puerto.
    public func prometheusArchivo(activar: Bool) async throws -> RespuestaPrometheus {
        try await decodificarB12(.prometheusArchivo(activar))
    }

    /// Exige confirmación de modelo, campo y valor antes de escribir retención.
    public func cambiarRetencion(
        _ cambio: CambioRetencion, confirmacion: ConfirmacionMutacion
    ) async throws -> RespuestaCambioRetencion {
        guard confirmacion.corresponde(
            objetivo: cambio.modelo, valores: [cambio.campo.rawValue, cambio.valor]
        ) else { throw ErrorBackend.confirmacionInvalida }
        return try await decodificarB12(.retencionCambio(cambio))
    }
}
