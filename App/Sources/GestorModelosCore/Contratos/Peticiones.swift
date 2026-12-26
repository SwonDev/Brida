//
//  Peticiones.swift — peticiones en curso y aborto puntual
//
//  Esquema canónico: el que publica el backend para uso y actividad en vivo.
//  Ninguna petición incluye texto de prompt ni de respuesta. Los campos
//  `prefill_*` pueden faltar: son estimaciones con fuente declarada, nunca un
//  cálculo propio de la app.
//

import Foundation

public enum FasePeticion: String, Codable, Sendable, Equatable {
    case prefill, generando, cancelando
}

public struct PeticionActiva: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    @Requerido public var instancia: String?
    /// La sesión de Trabajar que la manda; nula si es de otro programa.
    public var sesion: String?
    @Requerido public var modelo: String?
    @Requerido public var motor: String?
    @Requerido public var stream: Bool?
    public let fase: FasePeticion
    @Requerido public var inicio: Double?
    @Requerido public var transcurridoS: Double?
    @Requerido public var ttftS: Double?
    @Requerido public var trozos: Int?
    @Requerido public var bytesPeticion: Int?
    @Requerido public var promptTokensEstimados: Int?
    public var prefillPctEstimado: Int?
    public var prefillFuente: String?
    public var prefillP50SUsoReal: Double?

    public enum CodingKeys: String, CodingKey {
        case id, fase, instancia, sesion, modelo, motor, stream, inicio
        case transcurridoS = "transcurrido_s"
        case ttftS = "ttft_s"
        case trozos
        case bytesPeticion = "bytes_peticion"
        case promptTokensEstimados = "prompt_tokens_estimados"
        case prefillPctEstimado = "prefill_pct_estimado"
        case prefillFuente = "prefill_fuente"
        case prefillP50SUsoReal = "prefill_p50_s_uso_real"
    }
}

/// Una que aún no ha llegado al motor: espera su turno o a que se encienda su modelo.
public struct EsperaPeticion: Codable, Sendable, Equatable {
    public enum Fase: String, Codable, Sendable, Equatable {
        case turno, encendiendo
    }

    public let modelo: String
    public let instancia: String
    public var sesion: String?
    public let fase: Fase
    public let inicio: Double

    public init(modelo: String, instancia: String, sesion: String?, fase: Fase, inicio: Double) {
        self.modelo = modelo
        self.instancia = instancia
        self.sesion = sesion
        self.fase = fase
        self.inicio = inicio
    }
}

public struct RespuestaPeticiones: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let peticiones: [PeticionActiva]
    /// Nulo si el servicio es anterior.
    public var esperas: [EsperaPeticion]?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case peticiones, esperas, error
        case versionContrato = "version_contrato"
    }
}

/// La cancelación devuelve solo el ID aceptado; no informa de descargas ni de
/// otras peticiones porque no las toca.
public struct RespuestaAbortarPeticion: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    /// En error (`no-encontrada`, `orden`, `gestor`) la clave no se emite.
    public let abortada: String?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case abortada, error
        case versionContrato = "version_contrato"
    }
}
