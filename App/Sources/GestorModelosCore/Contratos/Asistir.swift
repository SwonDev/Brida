//
//  Asistir.swift — `modelos-control asistir --json-stdin`
//

import Foundation

public enum TareaAsistencia: String, Codable, Sendable, Equatable {
    case diagnosticar, mapaRazonamiento = "mapa_razonamiento", muestreoFicha = "muestreo_ficha"
}

public enum EstadoAsistencia: String, Codable, Sendable, Equatable {
    case ok, sinAgente = "sin_agente", ocupado, sinMemoria = "sin_memoria"
    case noSe = "no_se", cancelado, timeout, error
}

public struct EvidenciaAsistencia: Codable, Sendable, Equatable {
    public let fuente: String
    @Requerido public var fecha: String?
}

public struct PropuestaAsistencia: Codable, Sendable, Equatable {
    @Requerido public var referencia: ReferenciasPlan?
    public let idsArchivos: [String]
    public let motivo: String
    public let incertidumbres: [String]

    public enum CodingKeys: String, CodingKey {
        case referencia, motivo, incertidumbres
        case idsArchivos = "ids_archivos"
    }
}

public struct RespuestaAsistencia: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: EstadoAsistencia
    public let tarea: TareaAsistencia
    @Requerido public var resumen: String?
    public let evidencias: [EvidenciaAsistencia]
    public let propuesta: PropuestaAsistencia
    public let requiereConfirmacion: Bool
    public let error: ErrorContrato
    /// Aditivo `autopiloto`: procedencia del modelo local y petición de
    /// herramienta. Nunca habilita una acción por sí mismo.
    public let modeloId: String?
    public let solicitudHerramienta: SolicitudHerramientaAutopiloto?

    public enum CodingKeys: String, CodingKey {
        case estado, tarea, resumen, evidencias, propuesta, error
        case versionContrato = "version_contrato"
        case requiereConfirmacion = "requiere_confirmacion"
        case modeloId = "modelo_id"
        case solicitudHerramienta = "solicitud_herramienta"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = try c.decode(EstadoAsistencia.self, forKey: .estado)
        tarea = try c.decode(TareaAsistencia.self, forKey: .tarea)
        resumen = c.tolerante(String.self, .resumen)
        evidencias = c.tolerante([EvidenciaAsistencia].self, .evidencias) ?? []
        propuesta = try c.decode(PropuestaAsistencia.self, forKey: .propuesta)
        requiereConfirmacion = c.tolerante(Bool.self, .requiereConfirmacion) ?? true
        error = c.tolerante(ErrorContrato.self, .error) ?? .ninguno
        modeloId = c.tolerante(String.self, .modeloId)
        solicitudHerramienta = c.tolerante(SolicitudHerramientaAutopiloto.self, .solicitudHerramienta)
    }
}
