//
//  RespuestaMedidas.swift — benchmarks publicados por `modelos-control medidas`
//
//  Estructura: modelo → motor → tipo de medida → medición. No hay sobre de
//  contrato: el CLI imprime el objeto directamente.
//

import Foundation

public struct MedidaPublicada: Codable, Sendable, Equatable {
    public let fecha: String?
    public let versionMotor: String?
    public let contexto: Int?
    public let estado: String?
    public let pasadas: Int?
    public let tokSMediana: Double?
    public let completionTokensMediana: Int?
    public let calidad: String?
    public let origen: String?

    /// Métricas de entrada: benchmark (TTFT visible/total) y uso real derivado.
    public let ttftVisibleMedianaS: Double?
    public let totalMedianaS: Double?
    public let peticiones: Int?
    public let promptTokensP50: Int?
    public let promptTokensP90: Int?
    public let completionTokensP50: Int?
    public let completionTokensP90: Int?
    public let decodeTokSP50: Double?
    public let prefillP50S: Double?
    public let prefillP90S: Double?
    public let fraccionConCache: Double?
    public let prefillSinCacheTokSP50: Double?

    /// Campos propios de `uso-real`, que el DTO de benchmarks ignoraba.
    public let dias: Int?
    public let ttftP50S: Double?
    public let ttftP90S: Double?
    public let fraccionCacheP50: Double?
    public let fuentePrefill: [String]?

    public enum CodingKeys: String, CodingKey {
        case fecha, estado, contexto, pasadas, calidad, origen
        case versionMotor = "version_motor"
        case tokSMediana = "tok_s_mediana"
        case completionTokensMediana = "completion_tokens_mediana"
        case ttftVisibleMedianaS = "ttft_visible_mediana_s"
        case totalMedianaS = "total_mediana_s"
        case peticiones
        case promptTokensP50 = "prompt_tokens_p50"
        case promptTokensP90 = "prompt_tokens_p90"
        case completionTokensP50 = "completion_tokens_p50"
        case completionTokensP90 = "completion_tokens_p90"
        case decodeTokSP50 = "decode_tok_s_p50"
        case prefillP50S = "prefill_p50_s"
        case prefillP90S = "prefill_p90_s"
        case fraccionConCache = "fraccion_largos_con_cache_aparente"
        case prefillSinCacheTokSP50 = "prefill_sin_cache_tok_s_p50"
        case dias
        case ttftP50S = "ttft_p50_s"
        case ttftP90S = "ttft_p90_s"
        case fraccionCacheP50 = "fraccion_cache_p50"
        case fuentePrefill = "fuente_prefill"
    }
}

/// Identidad que aporta la estructura `modelo → motor → tipo` de `medidas`.
/// El objeto hoja no siempre repite esas claves (p. ej. `uso-real`).
public struct MedidaConContexto: Sendable, Equatable, Identifiable {
    public var id: String { "\(modelo)|\(motor)|\(tipo)" }

    public let modelo: String
    public let motor: String
    public let tipo: String
    public let medida: MedidaPublicada
}

public struct RespuestaMedidas: Codable, Sendable, Equatable {
    /// id de modelo → motor → tipo → medida
    public let porModelo: [String: [String: [String: MedidaPublicada]]]

    public init(porModelo: [String: [String: [String: MedidaPublicada]]]) {
        self.porModelo = porModelo
    }

    public init(from decoder: Decoder) throws {
        porModelo = try HojasPorModelo(from: decoder).porModelo
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        try contenedor.encode(porModelo)
    }

    /// Medida `benchmark` del motor indicado, si existe y está correcta.
    public func benchmark(modelo: String, motor: String) -> MedidaPublicada? {
        porModelo[modelo]?[motor]?["benchmark"]
            .flatMap { $0.estado == "ok" ? $0 : nil }
    }

    /// Todas las hojas del modelo, conservando la identidad del mapa externo.
    public func medidas(modelo: String) -> [MedidaConContexto] {
        let porMotor = porModelo[modelo] ?? [:]
        var todas: [MedidaConContexto] = []
        for motor in porMotor.keys.sorted() {
            guard let porTipo = porMotor[motor] else { continue }
            for tipo in porTipo.keys.sorted() {
                guard let medida = porTipo[tipo] else { continue }
                todas.append(MedidaConContexto(
                    modelo: modelo, motor: motor, tipo: tipo, medida: medida
                ))
            }
        }
        return todas.sorted {
            switch ($0.medida.tokSMediana, $1.medida.tokSMediana) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.id < $1.id
            }
        }
    }

    /// Perfil `uso-real` del motor indicado, sin mezclarlo con benchmarks.
    public func usoReal(modelo: String, motor: String) -> MedidaPublicada? {
        porModelo[modelo]?[motor]?["uso-real"]
    }

    /// Perfiles `uso-real` del modelo, uno por motor con el que se ha usado.
    public func usosReales(modelo: String) -> [MedidaConContexto] {
        medidas(modelo: modelo).filter { $0.tipo == "uso-real" }
    }

    /// Benchmarks correctos con tok/s, sin mezclar uso real ni pruebas locales.
    public func benchmarks(modelo: String) -> [MedidaConContexto] {
        medidas(modelo: modelo).filter {
            $0.tipo == "benchmark" && $0.medida.estado == "ok" && $0.medida.tokSMediana != nil
        }
    }
}
