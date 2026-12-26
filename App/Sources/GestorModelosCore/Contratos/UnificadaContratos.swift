//
//  UnificadaContratos.swift — contrato de `unificada estado|iniciar|parar|arranque`
//
//  El backend ya decide todo: la app solo muestra el estado real, la URL base
//  y las métricas publicadas. Un estado `error` es un dato válido, no un fallo
//  de lectura, así que la respuesta se decodifica aunque traiga `error`.
//  Nunca viaja aquí un token ni una clave.
//

import Foundation

/// Estado del interruptor tal como lo informa el backend.
public enum EstadoApiUnificada: Sendable, Equatable {
    case enMarcha, parada, error(codigo: String, mensaje: String)
}

public struct TokensUnificada: Codable, Sendable, Equatable {
    public let prompt: Int
    public let completion: Int
}

public struct RespuestaUnificada: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    @Requerido public var url: String?
    @Requerido public var puerto: Int?
    @Requerido public var pid: Int?
    @Requerido public var gestor: String?
    @Requerido public var peticiones: Int?
    @Requerido public var tokPorS: Double?
    @Requerido public var tokens: TokensUnificada?
    public let modelos: [String]
    public let arranqueAlIniciar: Bool
    public let error: ErrorContrato
    /// `manual` si la arrancó el interruptor; `arranque` si la arrancó el LaunchAgent. Nil en respuestas antiguas.
    public let origen: String?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, url, puerto, pid, gestor, peticiones, tokens, modelos, error, origen
        case tokPorS = "tok_por_s"
        case arranqueAlIniciar = "arranque_al_iniciar"
    }

    /// Lectura para la vista: `error` solo cuando el backend lo declara en `estado`.
    public var estadoApp: EstadoApiUnificada {
        switch estado {
        case "en_marcha": return .enMarcha
        case "parada": return .parada
        default:
            if case let .fallo(codigo, mensaje) = error {
                return .error(codigo: codigo, mensaje: mensaje)
            }
            return .error(codigo: "desconocido", mensaje: TextosZona02e.t("core.unificada-contratos.api-local-no-informo-estado"))
        }
    }
}

/// Respuesta de `unificada arranque`: en `preparar` describe lo que se instalaría y su huella; en `confirmar`, el resultado.
public struct RespuestaArranqueUnificada: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let accion: String
    public let activar: Bool
    public let ruta: String
    /// Puerto que usará la API cuando arranque al iniciar sesión (lo decide el backend).
    public let puerto: Int?
    public let explicacion: String
    public let huella: String
    public let arranqueAlIniciar: Bool
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case accion, activar, ruta, puerto, explicacion, huella, error
        case arranqueAlIniciar = "arranque_al_iniciar"
    }

}

/// Cuerpo de `unificada arranque --json-stdin`. La huella solo viaja al confirmar.
public struct EntradaArranqueUnificada: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let accion: String
    public let activar: Bool
    public let huella: String?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case accion, activar, huella
    }

    public init(accion: String, activar: Bool, huella: String? = nil) {
        versionContrato = 1
        self.accion = accion
        self.activar = activar
        self.huella = huella
    }

    public func datosJSON() throws -> Data {
        try JSONEncoder().encode(self)
    }
}
