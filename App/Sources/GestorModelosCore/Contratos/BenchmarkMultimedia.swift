//
//  BenchmarkMultimedia.swift — lectura del contrato `benchmark-multimedia` por
//  modalidad
//
//  Las series ya agrupan medidas con la misma clave_comparacion. La app usa
//  su mediana tal cual y nunca combina condiciones distintas.
//

import Foundation

public struct CondicionesBenchmarkMultimedia: Codable, Sendable, Equatable {
    public let motor: String?
    public let motorVersion: String?
    public let modelo: String?
    public let revision: String?
    public let cuantizacion: String?
    public let duracionS: Double?
    public let pasos: Int?
    public let lote: Int?

    public enum CodingKeys: String, CodingKey {
        case motor, modelo, revision, cuantizacion, pasos, lote
        case motorVersion = "motor_version"
        case duracionS = "duracion_s"
    }
}

/// Una serie de `benchmark-multimedia`, que contiene solo medidas con la misma
/// clave de comparación.
public struct SerieBenchmarkMultimedia: Codable, Sendable, Equatable {
    public let claveComparacion: String?
    public let modalidad: String?
    public let condiciones: CondicionesBenchmarkMultimedia?
    public let metrica: String?
    public let unidad: String?
    /// Sentido publicado por `benchmark-multimedia`: `menor`, `mayor` o null.
    public let mejor: String?
    public let n: Int?
    public let nConDato: Int?
    public let mediana: Double?
    public let minimo: Double?
    public let maximo: Double?
    public let ultima: String?

    public enum CodingKeys: String, CodingKey {
        case modalidad, condiciones, metrica, unidad, mejor, n, mediana, minimo, maximo, ultima
        case claveComparacion = "clave_comparacion"
        case nConDato = "n_con_dato"
    }
}

/// Parte de la respuesta `benchmark-multimedia --json` consumida por Motores.
/// Los demás campos del contrato se ignoran; no se necesita leer las medidas
/// crudas para presentar la estadística ya agrupada por `benchmark-multimedia`.
public struct RespuestaBenchmarkMultimedia: Codable, Sendable, Equatable, EnvolventeConError {
    public let versionContrato: VersionContrato
    public let capturado: String?
    public let series: [SerieBenchmarkMultimedia]
    public let truncado: Bool?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case capturado, series, truncado, error
        case versionContrato = "version_contrato"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        capturado = try c.decodeIfPresent(String.self, forKey: .capturado)
        series = try c.decodeIfPresent([SerieBenchmarkMultimedia].self, forKey: .series) ?? []
        truncado = try c.decodeIfPresent(Bool.self, forKey: .truncado)
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}
