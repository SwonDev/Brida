//
//  GatedHF.swift — tolerancia declarada en `planificar` y `explorar`: false,
//  auto, manual o null
//

import Foundation

/// Tolerancia declarada: HF mantiene `false`, `"auto"`, `"manual"` o `null`.
/// Cualquier otro valor (por ejemplo `true`) se rechaza.
public enum GatedHF: Codable, Sendable, Equatable {
    case ausente
    case abierto
    case automatico
    case manual

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.singleValueContainer()
        if contenedor.decodeNil() {
            self = .ausente
        } else if let valor = try? contenedor.decode(Bool.self) {
            guard valor == false else {
                throw DecodingError.dataCorruptedError(
                    in: contenedor, debugDescription: "gated solo admite false como booleano"
                )
            }
            self = .abierto
        } else {
            switch try contenedor.decode(String.self) {
            case "auto": self = .automatico
            case "manual": self = .manual
            default:
                throw DecodingError.dataCorruptedError(
                    in: contenedor, debugDescription: "gated desconocido"
                )
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        switch self {
        case .ausente: try contenedor.encodeNil()
        case .abierto: try contenedor.encode(false)
        case .automatico: try contenedor.encode("auto")
        case .manual: try contenedor.encode("manual")
        }
    }
}
