//
//  InstalarMotor.swift — `modelos-control motor instalar <id> --json`
//

import Foundation

public enum EstadoInstalacion: String, Codable, Sendable, Equatable {
    case aceptado, descargando, verificando, compilando, probando
    case promoviendo, completado, fallido, cancelando, cancelado
    /// Fase `preparado` emitida por el productor antes de la confirmación.
    case preparado
}

public struct RespuestaInstalacion: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var jobId: String?
    @Requerido public var motor: String?
    public let estado: EstadoInstalacion
    @Requerido public var version: String?
    @Requerido public var origenOficial: String?
    @Requerido public var sha256Esperado: String?
    public let sha256Verificado: Bool
    @Requerido public var paso: String?
    public let cancelable: Bool
    public let rollback: Rollback
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case motor, estado, version, paso, cancelable, rollback, error
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case origenOficial = "origen_oficial"
        case sha256Esperado = "sha256_esperado"
        case sha256Verificado = "sha256_verificado"
    }
}
