//
//  BackendCliente+Conversion.swift: conversión y cuantización
//
//  Las órdenes viven en `mcode-servidor --conversion` (el runner las enruta por
//  `orden.esConversion`). Un `error` del backend —`sin_memoria`, `destino_ocupado`,
//  una huella caducada— es un dato válido, así que se decodifica la respuesta aunque
//  traiga `error` y el código de salida sea 2; quien decide es `AlmacenConversion`.
//

import Foundation

/// Lo que la app necesita de la conversión. Protocolo para probar el almacén sin proceso.
public protocol ClienteConversion: Sendable {
    /// Catálogo cerrado de formatos y cuantizaciones que publica el backend.
    @concurrent
    func formatos() async throws -> RespuestaFormatosConversion
    /// Plan previo con RAM, disco, temporal y destino, o el error que lo impide.
    func planificar(_ entrada: EntradaPlanConversion) async throws -> RespuestaPlanConversion
    /// Encola el trabajo con la confirmación firmada; responde `aceptado` + `job_id`.
    func ejecutar(_ entrada: EntradaEjecutarConversion) async throws -> RespuestaPlanConversion
    /// Estado vivo de un trabajo (paso, progreso, resultado, error).
    func estado(_ jobId: String) async throws -> RespuestaEstadoConversion
    /// Cancelación con el mismo cerrojo que el inicio.
    func cancelar(_ jobId: String) async throws -> RespuestaEstadoConversion
}

extension BackendCliente: ClienteConversion {
    public func formatos() async throws -> RespuestaFormatosConversion {
        try await decodificarConversion(.conversionFormatos, jsonStdin: nil)
    }

    public func planificar(_ entrada: EntradaPlanConversion) async throws -> RespuestaPlanConversion {
        try await decodificarConversion(.conversionPlanificar, jsonStdin: try codificar(entrada))
    }

    public func ejecutar(_ entrada: EntradaEjecutarConversion) async throws -> RespuestaPlanConversion {
        try await decodificarConversion(.conversionEjecutar, jsonStdin: try codificar(entrada))
    }

    public func estado(_ jobId: String) async throws -> RespuestaEstadoConversion {
        try await decodificarConversion(.conversionEstado(jobId), jsonStdin: nil)
    }

    public func cancelar(_ jobId: String) async throws -> RespuestaEstadoConversion {
        try await decodificarConversion(.conversionCancelar(jobId), jsonStdin: nil)
    }

    /// Mismas opciones que el resto de stdin JSON: barras sin escapar (las rutas del
    /// origen las llevan) y claves ordenadas para que la huella sea estable.
    private func codificar<T: Encodable>(_ valor: T) throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(valor)
    }

    @concurrent
    private func decodificarConversion<T: Decodable>(_ orden: OrdenBackend,
                                                     jsonStdin: Data?) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
