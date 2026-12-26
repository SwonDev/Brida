//
//  FirmaBrida.swift — contrato público de la confirmación firmada.
//

import Foundation

/// Firma DER de CryptoKit expresada como base64, con los metadatos del contrato
/// `autopiloto`.
public struct DatosFirmaBrida: Codable, Sendable, Equatable {
    public let algoritmo: String
    public let fecha: String
    public let nonce: String
    public let valor: String
    /// Dominio firmado del formato v2: `ranura:<n>` o, `real` en la Brida de producción. `nil` es el v1 (sin
    /// la clave en el JSON), que solo producen los firmadores de prueba.
    public let dominio: String?

    public init(algoritmo: String = "ecdsa-p256-sha256", fecha: String, nonce: String, valor: String,
                dominio: String? = nil) {
        self.algoritmo = algoritmo
        self.fecha = fecha
        self.nonce = nonce
        self.valor = valor
        self.dominio = dominio
    }
}

/// Estado del registro público que mantiene `modelos-control firma estado`.
public struct RespuestaEstadoFirmaBrida: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let registrada: Bool
    public let huellaClave: String?
    public let registradaEl: String?
    public let modo: String
    public let algoritmo: String
    public let maxDesfaseS: Int
    public let acciones: [String: String]
    public let claves: [EstadoClavePublicaFirmaBrida]?
    public let operador: EstadoOperadorFirmaBrida?
    public let mensaje: String?
    public let error: ErrorContrato
    /// Hay clave registrada, pero el ancla del llavero aún no tiene alta (instalación anterior al ancla). La app la
    /// completa volviendo a registrar su clave con la prueba de alta. Ausente en backends anteriores: `false`.
    public let anclaPendiente: Bool

    private enum CodingKeys: String, CodingKey {
        case registrada, modo, algoritmo, acciones, claves, operador, mensaje, error
        case anclaPendiente = "ancla_pendiente"
        case versionContrato = "version_contrato"
        case huellaClave = "huella_clave"
        case registradaEl = "registrada_el"
        case maxDesfaseS = "max_desfase_s"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        registrada = try c.decode(Bool.self, forKey: .registrada)
        huellaClave = try c.decodeIfPresent(String.self, forKey: .huellaClave)
        registradaEl = try c.decodeIfPresent(String.self, forKey: .registradaEl)
        modo = try c.decode(String.self, forKey: .modo)
        algoritmo = try c.decode(String.self, forKey: .algoritmo)
        maxDesfaseS = try c.decode(Int.self, forKey: .maxDesfaseS)
        acciones = try c.decode([String: String].self, forKey: .acciones)
        claves = try c.decodeIfPresent([EstadoClavePublicaFirmaBrida].self, forKey: .claves)
        operador = try c.decodeIfPresent(EstadoOperadorFirmaBrida.self, forKey: .operador)
        mensaje = try c.decodeIfPresent(String.self, forKey: .mensaje)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        anclaPendiente = try c.decodeIfPresent(Bool.self, forKey: .anclaPendiente) ?? false
    }
}

/// Huella y estado público de una clave Brida; nunca incluye la clave pública ni material privado.
public struct EstadoClavePublicaFirmaBrida: Decodable, Sendable, Equatable {
    /// Qué clave es. La etiqueta solo es su nombre: nunca se decide con ella.
    public enum Clase: String, Decodable, Sendable {
        case principal, pruebas, otra
    }

    public let etiqueta: String
    /// `nil` si el servicio no la dice o dice otra: no vale como ninguna de las conocidas.
    public let clase: Clase?
    public let huellaClave: String
    public let estado: String
    public let registradaEl: String
    public let revocadaEl: String?

    private enum CodingKeys: String, CodingKey {
        case etiqueta, clase, estado
        case huellaClave = "huella_clave"
        case registradaEl = "registrada_el"
        case revocadaEl = "revocada_el"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        etiqueta = try c.decode(String.self, forKey: .etiqueta)
        clase = try c.decodeIfPresent(String.self, forKey: .clase).flatMap(Clase.init(rawValue:))
        huellaClave = try c.decode(String.self, forKey: .huellaClave)
        estado = try c.decode(String.self, forKey: .estado)
        registradaEl = try c.decode(String.self, forKey: .registradaEl)
        revocadaEl = try c.decodeIfPresent(String.self, forKey: .revocadaEl)
    }

    public func esActiva(_ clase: Clase) -> Bool { self.clase == clase && estado == "activa" }
}

/// Estado público de la clave de operador incluido por `firma estado`.
public struct EstadoOperadorFirmaBrida: Decodable, Sendable, Equatable {
    public let registrada: Bool
    public let huellaClave: String?
    public let registradaEl: String?
    public let revocadaEl: String?
    public let registradaAlgunaVez: Bool
    public let acciones: [String]
    public let mensaje: String?

    private enum CodingKeys: String, CodingKey {
        case registrada, acciones, mensaje
        case huellaClave = "huella_clave"
        case registradaEl = "registrada_el"
        case revocadaEl = "revocada_el"
        case registradaAlgunaVez = "registrada_alguna_vez"
    }
}

/// Resultado de `firma operador registrar|revocar --json-stdin`.
public struct RespuestaOperacionOperadorBrida: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let operador: EstadoOperadorFirmaBrida
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case operador, error
        case versionContrato = "version_contrato"
    }
}

public typealias RespuestaRevocarOperadorBrida = RespuestaOperacionOperadorBrida
public typealias RespuestaRegistrarOperadorBrida = RespuestaOperacionOperadorBrida

/// Entrada aditiva de `firma registrar`; jamás se envía la clave privada.
public struct EntradaRegistrarFirmaBrida: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let clavePublica: String
    public let rotacion: DatosFirmaBrida?
    /// Prueba del alta inicial para el ancla (firma v2 «real» de la clave nueva sobre `firma.brida.alta`).
    public let alta: DatosFirmaBrida?

    public init(clavePublica: String, rotacion: DatosFirmaBrida? = nil, alta: DatosFirmaBrida? = nil) {
        self.clavePublica = clavePublica
        self.rotacion = rotacion
        self.alta = alta
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case clavePublica = "clave_publica"
        case rotacion
        case alta
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Alta única de la clave «Brida Pruebas», autorizada por una confirmación local de Brida instalada.
public struct EntradaRegistrarPruebasBrida: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let etiqueta = "Brida Pruebas"
    public let clavePublica: String
    public let confirmacion: ConfirmacionFirmaBrida

    public init(clavePublica: String, firma: DatosFirmaBrida) {
        self.clavePublica = clavePublica
        confirmacion = ConfirmacionFirmaBrida(firma: firma)
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case etiqueta
        case clavePublica = "clave_publica"
        case confirmacion
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Sobre requerido por el backend al revocar una clave de operador.
public struct EntradaRevocarOperadorBrida: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let confirmacion: ConfirmacionFirmaBrida

    public init(firma: DatosFirmaBrida) {
        confirmacion = ConfirmacionFirmaBrida(firma: firma)
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case confirmacion
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

public struct ConfirmacionFirmaBrida: Encodable, Sendable, Equatable {
    public let firma: DatosFirmaBrida

    public init(firma: DatosFirmaBrida) {
        self.firma = firma
    }
}

/// Entrada para el primer registro de operador o una sustitución autorizada por Brida.
public struct EntradaRegistrarOperadorBrida: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let clavePublica: String
    public let confirmacion: ConfirmacionFirmaBrida?

    public init(clavePublica: String, firma: DatosFirmaBrida? = nil) {
        self.clavePublica = clavePublica
        confirmacion = firma.map(ConfirmacionFirmaBrida.init(firma:))
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case clavePublica = "clave_publica"
        case confirmacion
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
