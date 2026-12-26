//
//  AccionLocal.swift — acciones locales sin propagación remota
//

import Foundation

/// `modelo` exige literalmente `false`: `true` o `null` rompen el contrato.
public struct PropagacionRemotaFalsa: Codable, Sendable, Equatable {
    public let valor: Bool

    public init() { valor = false }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.singleValueContainer()
        let valor = try contenedor.decode(Bool.self)
        guard valor == false else {
            throw DecodingError.dataCorruptedError(
                in: contenedor, debugDescription: "La acción local exige la propagación remota desactivada"
            )
        }
        self.valor = valor
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        try contenedor.encode(valor)
    }
}

public enum AccionLocal: String, Codable, Sendable, Equatable {
    case cargar, descargar, liberar, reiniciar
    case cancelarDescarga = "cancelar-descarga"
}

public enum EstadoAccion: String, Codable, Sendable, Equatable {
    case preparado, aplicado, fallo, cancelado
}

public struct CambioAccion: Codable, Sendable, Equatable {
    public let campo: String
    @Requerido public var antes: String?
    @Requerido public var despues: String?

    public enum CodingKeys: String, CodingKey { case campo, antes, despues }
}

/// Huella que ata la confirmación a la acción, al modelo y al contexto exactos.
public struct ConfirmacionPreparada: Codable, Sendable, Equatable {
    public let requerida: Bool
    @Requerido public var huella: String?
    public let confirmado: Bool
    /// A quién se le corta algo si se para ahora. Al confirmar se devuelve tal cual: es el permiso de la persona.
    public let interrumpir: [CorteModelo]?
}

/// Un programa que recibe una respuesta del modelo o lo tiene abierto, con la frase que lo dice.
public struct CorteModelo: Codable, Sendable, Hashable {
    /// `nil` si alguien habla con el motor sin pasar por Brida.
    public let programa: String?
    public let contesta: Bool
    public let mensaje: String

    public init(programa: String?, contesta: Bool, mensaje: String) {
        self.programa = programa
        self.contesta = contesta
        self.mensaje = mensaje
    }
}

/// Modelo que la guardia podría liberar para hacer sitio, con su huella real y su uso.
public struct ModeloLiberable: Codable, Sendable, Equatable {
    public let id: String
    public let nombre: String
    @Requerido public var gib: Double?
    public let usuarios: [String]
    public let enVuelo: Int

    public enum CodingKeys: String, CodingKey {
        case id, nombre, gib, usuarios
        case enVuelo = "en_vuelo"
    }

    public var estaEnUso: Bool { enVuelo > 0 }
}

public struct AvisoTrabajo: Codable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
}

public struct RespuestaAccionLocal: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let accion: AccionLocal
    public let estado: EstadoAccion
    public let cambios: [CambioAccion]
    public let efectos: [String]
    public let propagacionRemota: PropagacionRemotaFalsa
    public let requiereConfirmacion: Bool
    public let error: ErrorContrato
    /// `modelo` con ejecución (carga por modelo): huella para confirmar y contexto decidido por el
    /// backend. Las respuestas antiguas no las traen y se leen igual.
    public let confirmacion: ConfirmacionPreparada?
    /// Contexto decidido por el backend. Claves nuevas: una respuesta antigua simplemente no las trae.
    public let contexto: Int?
    public let contextoMaxAhora: Int?
    public let liberables: [ModeloLiberable]?
    public let avisos: [AvisoTrabajo]?
    /// Qué pierden los de `confirmacion.interrumpir`.
    public let consecuencia: String?
    /// Todo lo que se pierde, en frases: los cortes, su consecuencia y los modelos que se apagan para que quepa.
    public let pierden: [String]?

    public enum CodingKeys: String, CodingKey {
        case accion, estado, cambios, efectos, error, confirmacion, contexto, liberables, avisos, consecuencia, pierden
        case versionContrato = "version_contrato"
        case propagacionRemota = "propagacion_remota"
        case requiereConfirmacion = "requiere_confirmacion"
        case contextoMaxAhora = "contexto_max_ahora"
    }
}
