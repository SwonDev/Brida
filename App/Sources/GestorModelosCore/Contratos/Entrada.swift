//
//  Entrada.swift — petición `modelos-control explorar --json-stdin`
//
//  HF solo admite `direction=-1`; Civitai solo `Trained|Merge` y
//  `allow_commercial_use` es siempre un array. El backend rechaza el resto.
//

import Foundation

/// Parámetro no documentado de `/api/models`: único valor válido `-1`.
public enum DireccionHF: Codable, Sendable, Equatable {
    case descendente

    public init() { self = .descendente }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.singleValueContainer()
        let valor = try contenedor.decode(Int.self)
        guard valor == -1 else {
            throw DecodingError.dataCorruptedError(
                in: contenedor, debugDescription: "HF solo admite direction=-1"
            )
        }
        self = .descendente
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        try contenedor.encode(-1)
    }
}

/// `Standard` queda fuera: el despliegue verificado devuelve 400.
public enum TipoCheckpoint: String, Codable, Sendable, Equatable { case trained = "Trained", merge = "Merge" }

/// Un repositorio y la fecha que publica su lista: si no ha cambiado, vale lo que ya se comprobó.
public struct RepoEncaje: Codable, Sendable, Equatable {
    public let repo: String
    public let actualizado: String?

    public init(repo: String, actualizado: String?) {
        self.repo = repo
        self.actualizado = actualizado
    }
}

public struct ReferenciaExplorar: Codable, Sendable, Equatable {
    public let repo: String?
    public let revision: String?
    public let ruta: String?
    public let modeloId: String?
    public let versionId: String?
    public let fileId: String?
    public let sha256: String?
    /// Solo en `encaje`: los repositorios que se comprueban juntos.
    public var repos: [RepoEncaje]? = nil
    /// Solo en `encaje`: contestar sin buscar otra versión de los que no caben, que es lo que más tarda.
    public var sinVersiones: Bool? = nil

    public enum CodingKeys: String, CodingKey {
        case sinVersiones = "sin_versiones"
        case repo, revision, ruta, sha256, repos
        case modeloId = "modelo_id"
        case versionId = "version_id"
        case fileId = "file_id"
    }
}

public struct FiltrosHF: Codable, Sendable, Equatable {
    public let filter: [String]?
    public let pipelineTag: String?
    public let author: String?
    public let gated: Bool?
    public let numParameters: String?
    public let sort: String?
    public let direction: DireccionHF?
    public let formatos: [String]?
    public let cuantizacion: String?
    public let bytesMinimos: Int?
    public let bytesMaximos: Int?
    public let licencia: String?
    public let cabeAhora: Bool?
    /// Etiqueta de librería y apps locales.
    public let libreria: String?
    public let apps: [String]?
    /// Contenido para adultos en HF; `nil` deja la clave ausente.
    public let contenidoAdultos: Bool?
    /// Idiomas aceptados por el filtro HF, hasta cinco códigos o `multilingual`.
    public var idiomas: [String]? = nil

    public var direccionEfectiva: DireccionHF { direction ?? .descendente }

    public enum CodingKeys: String, CodingKey {
        case filter, author, gated, sort, direction, formatos, cuantizacion, licencia, libreria, apps
        case pipelineTag = "pipeline_tag"
        case numParameters = "num_parameters"
        case bytesMinimos = "bytes_minimos"
        case bytesMaximos = "bytes_maximos"
        case cabeAhora = "cabe_ahora"
        case contenidoAdultos = "contenido_adultos"
        case idiomas
    }
}

public struct FiltrosCivitai: Codable, Sendable, Equatable {
    public let types: [String]?
    public let baseModels: [String]?
    public let checkpointType: TipoCheckpoint?
    public let tag: String?
    public let username: String?
    public let sort: String?
    public let period: String?
    public let supportsGeneration: Bool?
    public let formatos: [String]?
    public let bytesMinimos: Int?
    public let bytesMaximos: Int?
    public let allowNoCredit: Bool?
    /// Array en la entrada; un string singular provoca error de decodificación.
    public let allowCommercialUse: [String]?
    public let allowDerivatives: Bool?
    public let allowDifferentLicense: Bool?
    public let cabeAhora: Bool?
    /// Modalidades de la taxonomía común pedidas en la propia consulta de Civitai
    /// (`video`, `3d`…): el backend filtra con su tabla de `type` y `baseModel` y
    /// firma el cursor con ellas. Vacío o `nil` en HF y cuando no hay filtro.
    public var modalidades: [String]? = nil
    /// Solo modelos de hoy que Brida sabe usar: lo que enseña la sección sin nada escrito ni filtrado.
    public var vigentes: Bool? = nil
    /// «Contenido para adultos», encendido o apagado, en cada búsqueda de Civitai; nil (clave ausente) en lo demás.
    /// El campo heredado `nsfw` ya no se envía.
    public var contenidoAdultos: Bool? = nil

    public enum CodingKeys: String, CodingKey {
        case types, tag, username, sort, period, formatos, modalidades, vigentes
        case contenidoAdultos = "contenido_adultos"
        case baseModels = "base_models"
        case checkpointType = "checkpoint_type"
        case supportsGeneration = "supports_generation"
        case bytesMinimos = "bytes_minimos"
        case bytesMaximos = "bytes_maximos"
        case allowNoCredit = "allow_no_credit"
        case allowCommercialUse = "allow_commercial_use"
        case allowDerivatives = "allow_derivatives"
        case allowDifferentLicense = "allow_different_license"
        case cabeAhora = "cabe_ahora"
    }
}

public struct SolicitudExplorar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let proveedor: Proveedor
    public let operacion: OperacionExplorar
    public let consulta: String?
    public let cursor: String?
    public let limite: Int
    public let referencia: ReferenciaExplorar
    public let filtrosHf: FiltrosHF
    public let filtrosCivitai: FiltrosCivitai

    public enum CodingKeys: String, CodingKey {
        case proveedor, operacion, consulta, cursor, limite, referencia
        case versionContrato = "version_contrato"
        case filtrosHf = "filtros_hf"
        case filtrosCivitai = "filtros_civitai"
    }
}

public enum OperacionExplorar: String, Codable, Sendable, Equatable {
    case buscar, ficha, archivos, enums, porHash = "por_hash", encaje
}
