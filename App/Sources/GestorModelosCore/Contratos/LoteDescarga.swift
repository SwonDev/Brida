//
//  LoteDescarga.swift — condiciones de uso de una descarga conjunta
//

import Foundation

public enum UsoComercialLote: String, Codable, Sendable, Equatable {
    case libre, conLimite = "con_limite", no
    case desconocido

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .desconocido
    }
}

public struct CondicionLote: Codable, Sendable, Equatable {
    public let repo: String
    public let licencia: String
    public let url: String?
    public let usoComercial: UsoComercialLote
    /// Hay que aceptarlas antes en Hugging Face con la cuenta propia.
    public let acceso: Bool
    /// Restricción de la licencia explicada en el idioma de la persona, si la tiene.
    public let aviso: String?
    /// Territorios donde la licencia excluye el uso; `nil` si no excluye ninguno.
    public let territoriosExcluidos: [String]?
    /// `true` si no restringe por territorio o la región está permitida; `false` si la excluye; `nil` si hay
    /// restricción territorial y la región no se pudo leer o no consta.
    public let permitidoEnRegion: Bool?

    /// La de un modelo que ya está instalado: solo queda recordar la licencia, si la plantilla la dice.
    public init?(_ oficial: ModeloOficialPlantilla) {
        guard let repo = oficial.repo, let suya = oficial.licencia else { return nil }
        self.repo = repo
        licencia = suya.nombre
        url = suya.url
        usoComercial = suya.usoComercial
        acceso = false
        aviso = nil
        territoriosExcluidos = nil
        permitidoEnRegion = nil
    }

    private enum CodingKeys: String, CodingKey {
        case repo, licencia, url, acceso, aviso
        case usoComercial = "uso_comercial"
        case territoriosExcluidos = "territorios_excluidos"
        case permitidoEnRegion = "permitido_en_region"
    }

    public var urlLicencia: URL? { Self.segura(url) }
    public var paginaRepo: URL? { Self.segura("https://huggingface.co/\(repo)") }

    private static func segura(_ texto: String?) -> URL? {
        guard let texto, let url = URL(string: texto), url.scheme == "https", url.host() == "huggingface.co" else { return nil }
        return url
    }
}

/// Primera llamada para algo que aún no está instalado: `{version_contrato, lote}`.
public struct EntradaResolverLote: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let lote: String

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case lote
    }
}
