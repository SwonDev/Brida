//
//  BackendCliente+Sondas.swift — `asistir` y sondas aditivas de la app
//
//  Las tres órdenes viajan por el runner con lista cerrada. La entrada de
//  `asistir` se construye solo con texto y tareas reconocidas; la salida del
//  modelo se trata como una propuesta no confiable que el backend revalida.
//

import Foundation

/// Entrada de `asistir`: la tarea acotada y el texto que el usuario pegó. El
/// backend contrasta la propuesta del modelo con `explorar` antes de devolver
/// referencias.
public struct EntradaAsistencia: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let tarea: TareaAsistencia
    public let entrada: String
    public let evidencias: [String]
    /// Modelo local de conversación y, como mucho, una herramienta tipada por
    /// consulta. `ejecutar` no existe en la lista cerrada.
    public let modeloId: String?
    public let solicitudHerramienta: SolicitudHerramientaAutopiloto?
    /// Texto de los archivos que la persona adjuntó. El backend lo trata como datos ajenos.
    public let adjuntos: [ContenidoAdjuntoAsistente]

    public init(tarea: TareaAsistencia, entrada: String, evidencias: [String] = [],
                modeloId: String? = nil,
                solicitudHerramienta: SolicitudHerramientaAutopiloto? = nil,
                adjuntos: [ContenidoAdjuntoAsistente] = []) {
        self.tarea = tarea
        self.entrada = entrada
        self.evidencias = evidencias
        self.modeloId = modeloId
        self.solicitudHerramienta = solicitudHerramienta
        self.adjuntos = adjuntos
    }

    public enum CodingKeys: String, CodingKey {
        case tarea, entrada, evidencias, adjuntos, modeloId = "modelo_id"
        case solicitudHerramienta = "solicitud_herramienta"
        case versionContrato = "version_contrato"
    }
}

/// Rango de la lectura de `uso`. Los cuatro pasos de la interfaz fijan los
/// días; el modelo y el motor son filtros opcionales validados por la
/// allowlist.
public struct ParametrosUso: Sendable, Equatable {
    public let dias: Int
    public let modelo: String?
    public let motor: String?

    public init(dias: Int, modelo: String? = nil, motor: String? = nil) {
        self.dias = min(90, max(1, dias))
        self.modelo = modelo
        self.motor = motor
    }
}

extension BackendCliente {
    /// Asistente local acotado. Nunca ejecuta nada por sí mismo.
    public func asistir(_ entrada: EntradaAsistencia) async throws -> RespuestaAsistencia {
        try await decodificarB12(.asistir, jsonStdin: try JSONEncoder().encode(entrada))
    }

    /// Misma guardia que una carga real, evaluada para varios contextos.
    public func preverMemoria(_ entrada: EntradaPreverMemoria) async throws -> RespuestaPreverMemoria {
        try await decodificarB12(.preverMemoria, jsonStdin: try JSONEncoder().encode(entrada))
    }

    /// `uso` con rango y filtros: cada lectura es puntual y bajo demanda.
    public func uso(_ parametros: ParametrosUso) async throws -> RespuestaUso {
        try await decodificarB12(.usoRango(parametros))
    }
}
