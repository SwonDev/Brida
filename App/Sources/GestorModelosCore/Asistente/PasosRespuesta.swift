//
//  PasosRespuesta.swift — lo que hizo el Asistente para contestar, guardado con la respuesta
//

import Foundation

/// Una herramienta que usó y cómo acabó.
public struct PasoAsistente: Codable, Sendable, Equatable {
    public enum Estado: String, Codable, Sendable {
        case hecho
        /// Espera a que la persona lo apruebe en su tarjeta.
        case esperaPermiso
        /// La persona lo aprobó; hacerlo es de la respuesta siguiente.
        case permitido
        case rechazado
        case fallo
        /// La respuesta acabó antes que él: se detuvo o se cortó.
        case sinTerminar
        /// Solo mientras se contesta: nunca se guarda.
        case enCurso
    }

    /// Nombre de la herramienta en el catálogo.
    public let herramienta: String
    public var estado: Estado
    /// Por qué no salió, si se sabe.
    public var motivo: String?
    /// La petición de permiso, para anotar aquí lo que decida la persona.
    public var permiso: String?

    public init(herramienta: String, estado: Estado, motivo: String? = nil, permiso: String? = nil) {
        self.herramienta = herramienta
        self.estado = estado
        self.motivo = motivo
        self.permiso = permiso
    }
}

public struct PasosRespuesta: Codable, Sendable, Equatable {
    public var pasos: [PasoAsistente]
    /// Lo que tardó la respuesta entera.
    public let segundos: Double

    public init(pasos: [PasoAsistente], segundos: Double) {
        self.pasos = pasos
        self.segundos = segundos
    }
}
