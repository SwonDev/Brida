//
//  Capacidad.swift — memoria y capacidad reportadas por `modelos-control`.
//
//  La app conserva las cifras del backend. No calcula huellas, KV ni techos.
//

import Foundation

public enum ReservaCapacidad: String, CaseIterable, Codable, Sendable, Equatable, Identifiable {
    case imagen
    case video
    case audioVoz = "audio_voz"
    case musica
    case tresD = "3d"

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .imagen: TextosZona02e.t("core.presentacion-artefacto.imagen")
        case .video: TextosZona02e.t("core.presentacion-artefacto.video")
        case .audioVoz: TextosZona02e.t("core.b26-benchmarks-multimedia.voz")
        case .musica: TextosZona02e.t("core.presentacion-artefacto.musica")
        case .tresD: "3D"
        }
    }
}

public struct DeclaracionRedCapacidad: Codable, Sendable, Equatable {
    public let usa: Bool
}

public struct ReservasGeneracionCapacidad: Codable, Sendable, Equatable {
    public let valores: [String: Double?]

    public init(from decoder: Decoder) throws {
        valores = try decoder.singleValueContainer().decode([String: Double?].self)
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        try contenedor.encode(valores)
    }

    public func valor(_ reserva: ReservaCapacidad) -> Double? {
        valores[reserva.rawValue] ?? nil
    }
}

public struct ReservasCapacidad: Codable, Sendable, Equatable {
    public let sistemaGib: Double
    public let generacion: ReservasGeneracionCapacidad

    private enum CodingKeys: String, CodingKey {
        case generacion
        case sistemaGib = "sistema_gib"
    }
}

public struct MemoriaCapacidad: Codable, Sendable, Equatable {
    public let totalGib: Double?
    public let wiredGib: Double?
    public let libreGib: Double?
    /// La memoria en uso del Mac; `wiredGib` es solo la parte que no se puede mover. Nil con un servicio anterior.
    public let usadaGib: Double?
    public let presion: String?
    public let techoGib: Double?
    public let techoActualGib: Double?
    public let wiredReposoGib: Double?
    /// Lo que caben los modelos entre todos. Es la cifra que se enseña en toda la app; nil con un servicio anterior.
    public let paraModelosGib: Double?
    /// Lo que un modelo más puede ocupar ahora mismo: negativo si ya se pasa y nil si no se pudo medir.
    public let quedanParaModelosGib: Double?
    public let reservas: ReservasCapacidad

    private enum CodingKeys: String, CodingKey {
        case presion, reservas
        case totalGib = "total_gib"
        case wiredGib = "wired_gib"
        case libreGib = "libre_gib"
        case usadaGib = "usada_gib"
        case techoGib = "techo_gib"
        case techoActualGib = "techo_actual_gib"
        case wiredReposoGib = "wired_reposo_gib"
        case paraModelosGib = "para_modelos_gib"
        case quedanParaModelosGib = "quedan_para_modelos_gib"
    }
}

extension MemoriaCapacidad {
    /// El backend envía `presion` como entero (nivel de macOS: 1 normal, 2 aviso,
    /// 4 crítico); se acepta también texto para no romper con versiones antiguas.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalGib = try c.decodeIfPresent(Double.self, forKey: .totalGib)
        wiredGib = try c.decodeIfPresent(Double.self, forKey: .wiredGib)
        libreGib = try c.decodeIfPresent(Double.self, forKey: .libreGib)
        usadaGib = try c.decodeIfPresent(Double.self, forKey: .usadaGib)
        if let nivel = try? c.decodeIfPresent(Int.self, forKey: .presion) {
            switch nivel {
            case 1: presion = "normal"
            case 2: presion = "warning"
            case 4: presion = "critical"
            default: presion = String(nivel)
            }
        } else {
            presion = try? c.decodeIfPresent(String.self, forKey: .presion)
        }
        techoGib = try c.decodeIfPresent(Double.self, forKey: .techoGib)
        techoActualGib = try c.decodeIfPresent(Double.self, forKey: .techoActualGib)
        wiredReposoGib = try c.decodeIfPresent(Double.self, forKey: .wiredReposoGib)
        paraModelosGib = try c.decodeIfPresent(Double.self, forKey: .paraModelosGib)
        quedanParaModelosGib = try c.decodeIfPresent(Double.self, forKey: .quedanParaModelosGib)
        reservas = try c.decode(ReservasCapacidad.self, forKey: .reservas)
    }
}

public struct KVEnUsoCapacidad: Codable, Sendable, Equatable {
    public let tokens: Int?
    public let nCtx: Int?
    public let ranuras: Int?

    private enum CodingKeys: String, CodingKey {
        case tokens, ranuras
        case nCtx = "n_ctx"
    }
}

public struct ModeloMemoriaCapacidad: Codable, Sendable, Equatable {
    public let fuente: String?
    public let baseGib: Double?
    public let kvKibPorToken: Double?
    public let picoGeneracionGib: Double?
    public let kvTipo: String?
    public let puntos: Int?
    public let calibrado: String?

    private enum CodingKeys: String, CodingKey {
        case fuente, puntos, calibrado
        case baseGib = "base_gib"
        case kvKibPorToken = "kv_kib_por_token"
        case picoGeneracionGib = "pico_generacion_gib"
        case kvTipo = "kv_tipo"
    }
}

public struct ModeloCapacidad: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let motor: String?
    /// Lo que decía esta lectura. Si está en marcha ahora lo dice `ModelosEnMarcha`.
    public let cargadoAlLeer: Bool
    public let huellaGib: Double?
    public let kvEnUso: KVEnUsoCapacidad?
    public let modeloMemoria: ModeloMemoriaCapacidad
    public let contextoConfigurado: Int?
    public let contextoMaximoModelo: Int?
    public let memoriaAContexto: [String: Double?]
    public let necesitaGib: Double?
    public let cabeAhora: Bool?
    /// Los modelos encendidos que habría que apagar para que quepa; vacío si cabe o si ni así.
    public let apagar: [String]?
    public let contextoMaxAhora: Int?
    public let contextoMaxAbsoluto: Int?
    public let motivo: String?

    private enum CodingKeys: String, CodingKey {
        case id, motor, motivo, apagar
        case cargadoAlLeer = "cargado"
        case huellaGib = "huella_gib"
        case kvEnUso = "kv_en_uso"
        case modeloMemoria = "modelo_memoria"
        case contextoConfigurado = "contexto_configurado"
        case contextoMaximoModelo = "contexto_maximo_modelo"
        case memoriaAContexto = "memoria_a_contexto"
        case necesitaGib = "necesita_gib"
        case cabeAhora = "cabe_ahora"
        case contextoMaxAhora = "contexto_max_ahora"
        case contextoMaxAbsoluto = "contexto_max_absoluto"
    }

    public func coste(contexto: Int) -> Double? {
        memoriaAContexto[String(contexto)] ?? nil
    }

    /// Hasta dónde puede llegar, como lo prevé el servicio: su coste con el contexto configurado. Lo que ocupa ahora no es el
    /// tope, pero tampoco puede quedar por encima de él.
    public var previstaGib: Double? {
        let previsto = contextoConfigurado.flatMap { coste(contexto: $0) } ?? necesitaGib
        return [previsto, huellaGib].compactMap(\.self).max().flatMap { $0 > 0 ? $0 : nil }
    }

    public var contextosDisponibles: [Int] {
        memoriaAContexto.keys.compactMap(Int.init).sorted()
    }
}

public struct ModeloCombinacionCapacidad: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let contexto: Int
    public let gib: Double

    public var identificador: String { id }
}

public struct CombinacionCapacidad: Codable, Sendable, Equatable, Identifiable {
    public let modelos: [ModeloCombinacionCapacidad]
    public let totalGib: Double

    public var id: String { modelos.map(\.id).joined(separator: "+") }

    private enum CodingKeys: String, CodingKey {
        case modelos
        case totalGib = "total_gib"
    }
}

public struct RespuestaCapacidad: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String
    public let memoria: MemoriaCapacidad
    public let modelos: [ModeloCapacidad]
    public let combinaciones: [String: [CombinacionCapacidad]]
    public let notas: String
    public let red: DeclaracionRedCapacidad
    public let leeLlavero: Bool
    public let error: ErrorContrato
    /// La reserva y el techo seguro ya incluyen la presión observada.
    public let margenMemoria: MargenMemoriaDinamico?

    private enum CodingKeys: String, CodingKey {
        case capturado, memoria, modelos, combinaciones, notas, red, error
        case versionContrato = "version_contrato"
        case leeLlavero = "lee_llavero"
        case margenMemoria = "margen_memoria"
    }

    public func combinaciones(para reserva: ReservaCapacidad?) -> [CombinacionCapacidad] {
        combinaciones[reserva.map { "reserva_\($0.rawValue)" } ?? "sin_reserva"] ?? []
    }
}

public struct EntradaCapacidad: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let reserva: ReservaCapacidad?

    public init(reserva: ReservaCapacidad?) { self.reserva = reserva }

    private enum CodingKeys: String, CodingKey {
        case reserva
        case versionContrato = "version_contrato"
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

public struct ConfirmacionPreparadaCalibracion: Codable, Sendable, Equatable {
    public let requerida: Bool
    public let huella: String
    public let confirmado: Bool
}

public struct EntradaConfirmacionCalibracion: Codable, Sendable, Equatable {
    public let confirmado: Bool
    public let huella: String
    public let firma: DatosFirmaBrida

    public init(huella: String, firma: DatosFirmaBrida) {
        confirmado = true
        self.huella = huella
        self.firma = firma
    }
}

public struct EntradaCalibracionMemoria: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modelo: String
    public let contextos: [Int]?
    public let confirmacion: EntradaConfirmacionCalibracion?

    public init(modelo: String, contextos: [Int]? = nil,
                confirmacion: EntradaConfirmacionCalibracion? = nil) {
        self.modelo = modelo
        self.contextos = contextos
        self.confirmacion = confirmacion
    }

    private enum CodingKeys: String, CodingKey {
        case modelo, contextos, confirmacion
        case versionContrato = "version_contrato"
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Preparación y estado del trabajo `capacidad`. Los resultados adicionales del
/// backend se ignoran hasta que la interfaz necesite presentarlos.
public struct RespuestaCalibracionMemoria: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let tipo: String
    public let jobId: String?
    public let modelo: String?
    public let motor: String?
    public let contextos: [Int]
    public let efectos: [String]
    public let confirmacion: ConfirmacionPreparadaCalibracion?
    public let paso: String?
    public let progreso: ProgresoTrabajo?
    public let cancelable: Bool?
    public let red: DeclaracionRedCapacidad
    public let leeLlavero: Bool
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case estado, tipo, modelo, motor, contextos, efectos, confirmacion, paso, progreso, cancelable, red, error
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case leeLlavero = "lee_llavero"
    }
}
