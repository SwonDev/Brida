//
//  UsoContratos.swift — lectura agregada de uso, sin prompts ni respuestas
//
//  El backend publica `modelos-control uso --json` con aciertos de caché y
//  regresiones. Lo que no informa se conserva como "sin dato": una fila sin
//  muestras de caché nunca se convierte en un cero.
//

import Foundation

public struct FilaUso: Codable, Sendable, Equatable {
    public let periodo: String
    public let modelo: String
    public let motor: String
    @Requerido public var version: String?
    public let peticiones: Int
    public let promptTokens: Int
    public let completionTokens: Int
    @Requerido public var cachedTokens: Int?
    @Requerido public var promptTokensConCache: Int?
    @Requerido public var ttftMedioS: Double?
    @Requerido public var ttftMaxS: Double?
    @Requerido public var prefillMedioS: Double?
    @Requerido public var prefillTokS: Double?
    @Requerido public var decodeTokS: Double?
    @Requerido public var tasaCache: Double?
    @Requerido public var informaCache: Double?
    /// Con lo que se sacan los totales; nil con un servicio anterior.
    @Tolerante public var tiempos: TiemposUso? = nil

    public enum CodingKeys: String, CodingKey {
        case periodo, modelo, motor, peticiones, version, tiempos
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case cachedTokens = "cached_tokens"
        case promptTokensConCache = "prompt_tokens_con_cache"
        case ttftMedioS = "ttft_medio_s"
        case ttftMaxS = "ttft_max_s"
        case prefillMedioS = "prefill_medio_s"
        case prefillTokS = "prefill_tok_s"
        case decodeTokS = "decode_tok_s"
        case tasaCache = "tasa_cache"
        case informaCache = "informa_cache"
    }
}

/// Lo hecho y lo que se tardó en una fila: un total es una cosa entre la otra, no una media de medias.
public struct TiemposUso: Codable, Sendable, Equatable {
    public let ttftN: Int
    public let ttftS: Double
    public let prefillTokens: Int
    public let prefillS: Double
    public let decodeTokens: Int
    public let decodeS: Double

    public enum CodingKeys: String, CodingKey {
        case ttftN = "ttft_n", ttftS = "ttft_s", prefillTokens = "prefill_tokens", prefillS = "prefill_s"
        case decodeTokens = "decode_tokens", decodeS = "decode_s"
    }
}

public struct CacheMotorUso: Codable, Sendable, Equatable {
    public let modelo: String
    public let motor: String
    @Requerido public var version: String?
    public let peticiones: Int
    public let informaCache: Bool
    public let tasaCache: Double?
    public let desde: String?
    public let hasta: String?
    /// Segundos hasta la primera palabra, de media.
    @Tolerante public var ttftMedioS: Double? = nil
    /// Desde esta versión del motor el modelo tarda claramente más en contestar, y dura.
    @Tolerante public var masLento: Bool? = nil

    public enum CodingKeys: String, CodingKey {
        case modelo, motor, peticiones, desde, hasta, version
        case ttftMedioS = "ttft_medio_s"
        case masLento = "mas_lento"
        case informaCache = "informa_cache"
        case tasaCache = "tasa_cache"
    }
}

public extension RespuestaUso {
    /// Copia con otras filas, para filtros de presentación sin recalcular nada.
    func con(filas nuevas: [FilaUso]) -> RespuestaUso {
        RespuestaUso(versionContrato: versionContrato, error: error, dias: dias,
                     filas: nuevas, cache: cache, regresiones: regresiones, exactoDesde: exactoDesde)
    }
}

public struct RespuestaUso: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let error: ErrorContrato
    @Requerido public var dias: Double?
    public let filas: [FilaUso]
    public let cache: [CacheMotorUso]
    public let regresiones: [String]
    /// La primera hora con las cifras seguras; antes puede haber peticiones contadas dos veces. Nil si lo son todas.
    @Tolerante public var exactoDesde: String? = nil

    public enum CodingKeys: String, CodingKey {
        case error, dias, filas, cache, regresiones
        case exactoDesde = "exacto_desde"
        case versionContrato = "version_contrato"
    }
}
