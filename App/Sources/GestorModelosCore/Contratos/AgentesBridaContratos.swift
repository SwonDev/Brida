//
//  AgentesBridaContratos.swift — contrato de `agentes estado|asegurar|activar|retirar|desinstalar`
//
//  Las tareas que launchd ejecuta con la ventana cerrada. El backend decide qué falta
//  y qué se puede tocar; la app enseña el resultado y ofrece quitarlas.
//

import Foundation

public struct TareaAgenteBrida: Codable, Sendable, Equatable {
    public let etiqueta: String
    /// Qué hizo la orden con ella; nil en `estado`, que solo lee.
    public let resultado: String?
}

public struct RespuestaAgentesBrida: Codable, Sendable, Equatable {
    public enum Situacion: Sendable, Equatable {
        case enMarcha
        /// Hay un modelo respondiendo: no se ha quitado nada y falta que la persona lo confirme.
        case enUso
        /// Falta alguna o apunta a otra copia: Brida la pone al día cuando deja de usarse.
        case pendiente
        /// La persona las quitó.
        case retiradas
        /// Brida no está en Aplicaciones y macOS no puede ejecutarlas desde donde está.
        case ubicacion(String)
        case error(String)
    }

    public let versionContrato: Int
    public let estado: String
    /// `false` si la persona pidió quitarlas.
    public let activas: Bool
    public let detalle: String?
    public let tareas: [TareaAgenteBrida]
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, activas, detalle, tareas, error
    }

    public var situacion: Situacion {
        if case let .fallo(_, mensaje) = error { return .error(mensaje) }
        // Antes que `activas`: con las tareas ya quitadas también puede haber un modelo respondiendo.
        if estado == "en_uso" { return .enUso }
        if !activas { return .retiradas }
        switch estado {
        case "ubicacion": return .ubicacion(detalle ?? "")
        case "ok": return tareas.contains { $0.resultado == "aplazada" } ? .pendiente : .enMarcha
        default: return .pendiente
        }
    }
}
