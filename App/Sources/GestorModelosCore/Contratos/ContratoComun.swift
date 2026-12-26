//
//  ContratoComun.swift — tipos compartidos por las órdenes de la app (contrato
//  común)
//
//  Regla de decodificación: estricta salvo en los puntos que el contrato
//  declara tolerantes (`gated` conserva false/"auto"/"manual"/null y `error`
//  puede ser null). `error` y `version_contrato` son obligatorios: su ausencia
//  falla.
//

import Foundation

/// `version_contrato` solo admite 1; un valor distinto invalida la respuesta.
public struct VersionContrato: Codable, Sendable, Equatable {
    public let valor: Int

    public init() { valor = 1 }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.singleValueContainer()
        let valor = try contenedor.decode(Int.self)
        guard valor == 1 else {
            throw DecodingError.dataCorruptedError(
                in: contenedor,
                debugDescription: "La versión del servicio local no es la esperada"
            )
        }
        self.valor = valor
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        try contenedor.encode(valor)
    }
}

/// `error:null` en éxito; en fallo exige `codigo` y `mensaje`. La clave debe existir.
public enum ErrorContrato: Codable, Sendable, Equatable {
    case ninguno
    case fallo(codigo: String, mensaje: String)

    private enum Claves: String, CodingKey { case codigo, mensaje }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.singleValueContainer()
        if contenedor.decodeNil() {
            self = .ninguno
            return
        }
        let objeto = try decoder.container(keyedBy: Claves.self)
        self = .fallo(
            codigo: try objeto.decode(String.self, forKey: .codigo),
            mensaje: try objeto.decode(String.self, forKey: .mensaje)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        switch self {
        case .ninguno:
            try contenedor.encodeNil()
        case let .fallo(codigo, mensaje):
            var objeto = encoder.container(keyedBy: Claves.self)
            try objeto.encode(codigo, forKey: .codigo)
            try objeto.encode(mensaje, forKey: .mensaje)
        }
    }
}

/// Declaración de red/coste presente en `planificar`, `explorar`, `plan ejecutar` y
/// `trabajo`. Envolvente mínima del despachador cuando la orden falla antes de producir un
/// DTO completo.
public struct EnvolventeError: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case estado, error
        case versionContrato = "version_contrato"
    }
}

public struct RedDeclarada: Codable, Sendable, Equatable {
    public let usa: Bool
    public let proveedores: [String]
    public let peticionesEstimadas: Int?
    public let costeConocido: String?

    public enum CodingKeys: String, CodingKey {
        case usa, proveedores
        case peticionesEstimadas = "peticiones_estimadas"
        case costeConocido = "coste_conocido"
    }
}

public enum EstadoPropagacion: String, Codable, Sendable, Equatable {
    case noIniciada = "no_iniciada"
    case pendiente
    case enCurso = "en_curso"
    case completada
    case fallida
    case noAplica = "no_aplica"
    case desconocido
}

/// Sin señal verificable el backend informa `desconocido`, nunca `completada`.
public struct Propagacion: Codable, Sendable, Equatable {
    public let automatizacion: String?
    public let estado: EstadoPropagacion
    public let destinos: [String]
    public let iniciadaPorApp: Bool

    public enum CodingKeys: String, CodingKey {
        case automatizacion, estado, destinos
        case iniciadaPorApp = "iniciada_por_app"
    }
}

public struct Rollback: Codable, Sendable, Equatable {
    public let disponible: Bool
    public let estado: String?
}

public struct ProgresoTrabajo: Codable, Sendable, Equatable {
    public let hechos: Int?
    public let total: Int?
    public let unidad: String?

    public init(hechos: Int?, total: Int?, unidad: String?) {
        self.hechos = hechos
        self.total = total
        self.unidad = unidad
    }
}
