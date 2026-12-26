//
//  MedidasCurvas.swift — lectura tipada de `modelos-control medidas --json`
//
//  Coexiste con `RespuestaMedidas`: aquí se decodifican los tipos con `resumen`
//  anidado —`prefill` por longitud y `decode-profundidad`— y el barrido
//  `paralelo-2` (dos usuarios), que el DTO de benchmarks no expone. Ningún
//  punto se interpola: los valores ausentes o cancelados se descartan.
//

import Foundation

public struct DetalleCurva: Codable, Sendable, Equatable {
    public let promptTokens: Int?
    public let ttftFrioS: Double?
    public let prefillFrioTokS: Double?
    public let ttftCalienteS: Double?
    public let ttftIncrementalS: Double?
    public let decodeTokS: Double?
    public let ttftS: Double?
    public let cancelada: Bool?

    public enum CodingKeys: String, CodingKey {
        case cancelada
        case promptTokens = "prompt_tokens"
        case ttftFrioS = "ttft_frio_s"
        case prefillFrioTokS = "prefill_frio_tok_s"
        case ttftCalienteS = "ttft_caliente_s"
        case ttftIncrementalS = "ttft_incremental_s"
        case decodeTokS = "decode_tok_s"
        case ttftS = "ttft_s"
    }
}

public struct PuntoCurva: Sendable, Equatable, Identifiable {
    public var id: String { clave }
    public let clave: String
    public let longitud: Int
    public let detalle: DetalleCurva
}

public struct HojaCurva: Codable, Sendable, Equatable {
    public let fecha: String?
    public let versionMotor: String?
    public let contexto: Int?
    public let estado: String?
    public let pasadas: Int?
    public let origen: String?
    public let prompt: String?
    public let resumen: [String: DetalleCurva]?
    public let tokSMediana: Double?
    public let tokSAgregado: Double?
    public let paredS: Double?

    /// Tipo declarado por la hoja: `benchmark`, `uso-real`, `embeddings`,
    /// `decision`… Nunca se deduce del valor para no mezclar escalas.
    public let tipo: String?
    /// Métricas propias de embeddings y decisión. No son tok/s.
    public let acierto: Double?
    public let casos: Int?
    public let textosS: Double?
    public let latenciaP50Ms: Double?
    public let latenciaP95Ms: Double?
    public let cobertura: Double?

    public enum CodingKeys: String, CodingKey {
        case fecha, contexto, estado, pasadas, origen, prompt, resumen, tipo
        case versionMotor = "version_motor"
        case tokSMediana = "tok_s_mediana"
        case tokSAgregado = "tok_s_agregado"
        case paredS = "pared_s"
        case acierto, casos, cobertura
        case textosS = "textos_s"
        case latenciaP50Ms = "latencia_p50_ms"
        case latenciaP95Ms = "latencia_p95_ms"
    }
}

public struct RespuestaCurvas: Codable, Sendable, Equatable {
    public let porModelo: [String: [String: [String: HojaCurva]]]

    public init(porModelo: [String: [String: [String: HojaCurva]]]) {
        self.porModelo = porModelo
    }

    public init(from decoder: Decoder) throws {
        porModelo = try HojasPorModelo(from: decoder).porModelo
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        try contenedor.encode(porModelo)
    }

    public func motores(modelo: String) -> [String] {
        (porModelo[modelo] ?? [:]).keys.sorted()
    }

    public func hoja(modelo: String, motor: String, tipo: String) -> HojaCurva? {
        porModelo[modelo]?[motor]?[tipo]
    }

    /// Puntos válidos, ordenados por la longitud declarada en la clave del mapa.
    public func puntos(modelo: String, motor: String, tipo: String) -> [PuntoCurva] {
        guard let resumen = hoja(modelo: modelo, motor: motor, tipo: tipo)?.resumen else { return [] }
        return resumen.compactMap { clave, detalle in
            guard detalle.cancelada != true, let longitud = Int(clave) else { return nil }
            return PuntoCurva(clave: clave, longitud: longitud, detalle: detalle)
        }
        .sorted { $0.longitud < $1.longitud }
    }
}
