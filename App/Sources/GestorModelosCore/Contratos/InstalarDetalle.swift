//
//  InstalarDetalle.swift — detalle de la propuesta y del job de instalación
//
//  `RespuestaInstalacion` cubre el contrato mínimo. Esta lectura añade los
//  campos que la app debe mostrar antes de confirmar —huella, destino,
//  compilación, prueba, progreso y red— sin editar el DTO compartido.
//

import Foundation

public struct ConfirmacionMotor: Codable, Sendable, Equatable {
    public let requerida: Bool
    @Requerido public var huella: String?
    public let confirmado: Bool
    public let firma: DatosFirmaBrida?
}

public struct DestinoMotor: Codable, Sendable, Equatable {
    @Requerido public var ruta: String?
    public let stagingNvme: Bool

    public enum CodingKeys: String, CodingKey {
        case ruta
        case stagingNvme = "staging_nvme"
    }
}

public struct CompilacionMotor: Codable, Sendable, Equatable {
    @Requerido public var maxJobs: Int?
    @Requerido public var makeflags: String?
    @Requerido public var cmakeBuildParallelLevel: String?

    public enum CodingKeys: String, CodingKey {
        case maxJobs = "max_jobs"
        case makeflags
        case cmakeBuildParallelLevel = "cmake_build_parallel_level"
    }
}

public struct PruebaMotor: Codable, Sendable, Equatable {
    public let turnoSeparado: Bool
    @Requerido public var estado: String?
    @Requerido public var detalle: String?

    public enum CodingKeys: String, CodingKey {
        case estado, detalle
        case turnoSeparado = "turno_separado"
    }
}

public struct ProgresoMotor: Codable, Sendable, Equatable {
    public let fases: [String]
    public let pasos: [String]
}

/// El veto que la persona tiene que aceptar para instalar o usar esta versión.
public struct VetoPropuestaMotor: Codable, Sendable, Equatable {
    public let causa: CausaVetoMotor
    public let motivo: String?
    public let cves: [String]
}

/// Resultado de `motor-instalar deshacer`.
public struct RespuestaDeshacerDecisionMotor: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case estado, error
        case versionContrato = "version_contrato"
    }
}

public struct RespuestaInstalacionDetalle: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var jobId: String?
    @Requerido public var motor: String?
    public let estado: String
    @Requerido public var version: String?
    @Requerido public var origenOficial: String?
    @Requerido public var sha256Esperado: String?
    public let sha256Verificado: Bool
    @Requerido public var paso: String?
    public let cancelable: Bool
    public let rollback: Rollback
    @Requerido public var red: RedDeclarada?
    @Requerido public var confirmacion: ConfirmacionMotor?
    @Requerido public var destino: DestinoMotor?
    @Requerido public var compilacion: CompilacionMotor?
    @Requerido public var prueba: PruebaMotor?
    @Requerido public var progreso: ProgresoMotor?
    /// Texto publicado por la release resuelta para esta instalación.
    @Tolerante public var notasRelease: String? = nil
    @Tolerante public var releaseNotes: String? = nil
    public let veto: VetoPropuestaMotor?
    /// Integridad de los motores que se instalan desde un commit fijado, sin archivo con hash.
    @Tolerante public var commitEsperado: String? = nil
    /// Lo que ocupará instalado y lo que se descarga; faltan si el gestor no los conoce antes de empezar.
    @Tolerante public var bytesInstalado: Int64? = nil
    @Tolerante public var bytesArtefacto: Int64? = nil
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case bytesInstalado = "bytes_instalado"
        case bytesArtefacto = "bytes_artefacto"
        case motor, estado, paso, cancelable, rollback, red, error
        case confirmacion, destino, compilacion, prueba, progreso, veto
        case commitEsperado = "commit_esperado"
        case notasRelease = "notas_release"
        case releaseNotes = "release_notes"
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case version
        case origenOficial = "origen_oficial"
        case sha256Esperado = "sha256_esperado"
        case sha256Verificado = "sha256_verificado"
    }
}

extension RespuestaInstalacionDetalle {
    public var textoNotasRelease: String? { notasRelease ?? releaseNotes }
    /// Lo que ocupará o, si no se sabe, lo que se descarga. Nunca un cero, que querría decir «sin dato».
    public var bytesDeLaInstalacion: Int64? { [bytesInstalado, bytesArtefacto].compactMap { $0 }.first { $0 > 0 } }
    /// Hash del archivo o commit fijado: lo que la confirmación ata.
    public var integridadEsperada: String? { sha256Esperado ?? commitEsperado }
}
