//
//  ServidorMotorContratos.swift: contrato de `servidor-motor estado|preparar|confirmar`
//
//  El backend decide todo: la app pinta el estado real de cada instancia, el resumen que se
//  prepara y el resultado de confirmar. Un `error` del backend es un dato válido (p. ej. una huella
//  que ya no coincide), así que las respuestas se decodifican aunque traigan `error`.
//

import Foundation

/// Acción sobre un servidor de motor. El backend solo acepta estos tres verbos.
public enum AccionServidorMotor: String, Codable, Sendable, Equatable, CaseIterable {
    case arrancar, parar, reiniciar
}

public struct ErrorServidorMotor: Codable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
}

/// Una instancia del gestor con su servidor de motor, tal como está ahora.
public struct InstanciaServidorMotor: Codable, Sendable, Equatable, Identifiable {
    /// Identificador estable de la instancia (`mcode`, `omp`…): solo viaja en las órdenes.
    public let instancia: String
    /// Nombre que ve la persona («MiniMax Code · OpenCode»), decidido por el backend.
    public let nombre: String
    public let puerto: Int
    public let servicio: String?
    public let simulada: Bool
    public let activa: Bool
    public let motor: String?
    public let enVuelo: Int
    /// Versión que sirve el proceso, si la publica.
    public let version: String?

    public var id: String { instancia }

    public enum CodingKeys: String, CodingKey {
        case instancia, nombre, puerto, servicio, simulada, activa, motor, version
        case enVuelo = "en_vuelo"
    }
}

public struct RespuestaEstadoServidorMotor: Codable, Sendable, Equatable {
    public let estado: String
    public let error: ErrorServidorMotor?
    public let instancias: [InstanciaServidorMotor]?
}

/// Resumen exacto de lo que haría la acción, con la huella que la confirma.
public struct PreparacionServidorMotor: Codable, Sendable, Equatable {
    public let instancia: String
    public let nombre: String
    public let puerto: Int
    public let servicio: String?
    public let simulada: Bool
    public let activa: Bool
    public let motor: String?
    public let enVuelo: Int
    public let accion: AccionServidorMotor
    public let huella: String

    public enum CodingKeys: String, CodingKey {
        case instancia, nombre, puerto, servicio, simulada, activa, motor, accion, huella
        case enVuelo = "en_vuelo"
    }
}

public struct RespuestaPrepararServidorMotor: Codable, Sendable, Equatable {
    public let estado: String
    public let error: ErrorServidorMotor?
    public let preparacion: PreparacionServidorMotor?
}

/// Lo que se envía por stdin al confirmar. `forzar` solo es true tras mostrar las peticiones en curso.
public struct EntradaConfirmarServidorMotor: Codable, Sendable, Equatable {
    /// Contrato app↔backend: toda orden nueva por stdin lo declara.
    public let versionContrato: Int
    public let accion: AccionServidorMotor
    public let instancia: String
    public let huella: String
    public let forzar: Bool

    public init(accion: AccionServidorMotor, instancia: String, huella: String, forzar: Bool,
                versionContrato: Int = 1) {
        self.versionContrato = versionContrato
        self.accion = accion
        self.instancia = instancia
        self.huella = huella
        self.forzar = forzar
    }

    public enum CodingKeys: String, CodingKey {
        case accion, instancia, huella, forzar
        case versionContrato = "version_contrato"
    }
}

public struct ResultadoServidorMotor: Codable, Sendable, Equatable {
    public let instancia: String
    public let nombre: String
    public let puerto: Int
    public let servicio: String?
    public let simulada: Bool
    public let activa: Bool
    public let motor: String?
    public let enVuelo: Int
    public let accion: AccionServidorMotor
    /// Ausente cuando la confirmación se rechaza antes de actuar.
    public let cambio: Bool?

    public enum CodingKeys: String, CodingKey {
        case instancia, nombre, puerto, servicio, simulada, activa, motor, accion, cambio
        case enVuelo = "en_vuelo"
    }
}

public struct RespuestaConfirmarServidorMotor: Codable, Sendable, Equatable {
    public let estado: String
    public let error: ErrorServidorMotor?
    public let resultado: ResultadoServidorMotor?
}
