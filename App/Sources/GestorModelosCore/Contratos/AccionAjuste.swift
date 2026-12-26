//
//  AccionAjuste.swift — resultado de `ajuste <nombre> ... --json|--json-stdin`
//
//  El backend devuelve `preparado` con una huella antes de aplicar. Solo la
//  forma de confirmación, con la misma huella por stdin, puede llegar a
//  `aplicado`. Sin señal verificable la propagación se muestra desconocida.
//

import Foundation

public enum EstadoAccionAjuste: String, Codable, Sendable, Equatable {
    case preparado, aplicado, fallo, error
}

public struct ConfirmacionAjuste: Codable, Sendable, Equatable {
    public let requerida: Bool
    @Requerido public var huella: String?
    public let confirmado: Bool

    public enum CodingKeys: String, CodingKey {
        case requerida, huella, confirmado
    }
}

public struct RespuestaAccionAjuste: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let accion: String
    public let estado: EstadoAccionAjuste
    @Requerido public var cambios: [String]?
    @Requerido public var efectos: [String]?
    @Requerido public var propagacion: Propagacion?
    public let requiereConfirmacion: Bool
    @Requerido public var confirmacion: ConfirmacionAjuste?
    /// El backend solo emite `salida` cuando llega a aplicar la orden.
    public let salida: [String]?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case accion, estado, cambios, efectos, propagacion
        case confirmacion, salida, error
        case requiereConfirmacion = "requiere_confirmacion"
        case versionContrato = "version_contrato"
    }
}

/// Cuerpo de stdin de la confirmación. La clave está fijada por el backend.
public struct ConfirmacionAjusteEntrada: Encodable, Sendable {
    public let versionContrato: VersionContrato
    public let confirmacion: ConfirmacionDatos

    public struct ConfirmacionDatos: Encodable, Sendable {
        public let confirmado: Bool
        public let huella: String
        public let firma: DatosFirmaBrida

        public enum CodingKeys: String, CodingKey {
            case confirmado, huella, firma
        }
    }

    public enum CodingKeys: String, CodingKey {
        case confirmacion
        case versionContrato = "version_contrato"
    }

    public init(huella: String, firma: DatosFirmaBrida) {
        versionContrato = VersionContrato()
        confirmacion = ConfirmacionDatos(confirmado: true, huella: huella, firma: firma)
    }
}
