//
//  EjecutarPlan.swift — `modelos-control plan ejecutar <plan_id> --json`
//

import Foundation

public enum EstadoEjecucion: String, Codable, Sendable, Equatable {
    case aceptado, preparando, descargando, verificando
    case instalandoMotor = "instalando_motor"
    case probando, alta, propagando
    case completado, fallido, cancelando, cancelado
    /// El productor informa `preparado` antes de aceptar el plan.
    case preparado
}

public struct ArchivoEjecucion: Codable, Sendable, Equatable {
    public let nombre: String
    @Requerido public var bytesTotal: Int?
    public let bytesHechos: Int
    @Requerido public var sha256Esperado: String?
    public let sha256Verificado: Bool

    public enum CodingKeys: String, CodingKey {
        case nombre
        case bytesHechos = "bytes_hechos"
        case sha256Verificado = "sha256_verificado"
        case bytesTotal = "bytes_total"
        case sha256Esperado = "sha256_esperado"
    }
}

public struct RespuestaEjecucion: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var planId: String?
    @Requerido public var jobId: String?
    public let estado: EstadoEjecucion
    @Requerido public var paso: String?
    public let archivos: [ArchivoEjecucion]
    public let efectos: [String]
    public let propagacion: Propagacion
    public let cancelable: Bool
    public let rollback: Rollback
    /// Huella de la preparación (`plan ejecutar <id>` sin `--json`). Aditivo.
    public let huella: String?
    public let operacionId: String?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case huella
        case operacionId = "operacion_id"
        case estado, paso, archivos, efectos, propagacion, cancelable, rollback, error
        case versionContrato = "version_contrato"
        case planId = "plan_id"
        case jobId = "job_id"
    }
}

/// Cuerpo de stdin de `plan ejecutar <plan_id> --json`: `version_contrato` 1, la
/// confirmación y, si existe, el `operacion_id` de transporte. Solo con
/// `confirmado=true` y la huella del backend (`planificar` o preparación) el plan
/// se ejecuta; cualquier otra cosa devuelve el error «confirmacion» sin ejecutar
/// nada.
public struct ConfirmacionPlanEntrada: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let confirmacion: Datos
    public let operacionId: String?

    public struct Datos: Encodable, Sendable, Equatable {
        public let requerida: Bool
        public let huella: String
        public let confirmado: Bool
        public let firma: DatosFirmaBrida?
    }

    public init(huella: String, firma: DatosFirmaBrida, operacionId: String? = nil) {
        confirmacion = Datos(requerida: true, huella: huella, confirmado: true, firma: firma)
        self.operacionId = operacionId
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case confirmacion
        case operacionId = "operacion_id"
    }

    /// Serialización determinista (claves ordenadas, sin escapar `/`).
    public func datosJSON() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(self)
    }
}
