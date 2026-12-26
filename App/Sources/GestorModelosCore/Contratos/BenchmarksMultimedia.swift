//
//  BenchmarksMultimedia.swift — benchmarks agrupados por modalidad.
//

import Foundation

public enum ModalidadBenchmarkMultimedia: String, CaseIterable, Codable, Sendable, Equatable, Identifiable {
    case imagen, video, musica
    case audioVoz = "audio_voz"
    case tresD = "3d"
    case embeddings, decision

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .imagen: TextosZona02e.t("core.presentacion-artefacto.imagen")
        case .video: TextosZona02e.t("core.presentacion-artefacto.video")
        case .musica: TextosZona02e.t("core.presentacion-artefacto.musica")
        case .audioVoz: TextosZona02e.t("core.b26-benchmarks-multimedia.voz")
        case .tresD: "3D"
        case .embeddings: TextosZona02e.t("core.presentacion-artefacto.busqueda-significado")
        case .decision: TextosZona02e.t("core.presentacion-artefacto.decision")
        }
    }

    public var admiteMedicionEstandar: Bool {
        // 3D exige una imagen de entrada; su medida sale de la generación.
        self != .tresD && self != .embeddings && self != .decision
    }
}

/// Valor JSON conservado tal cual en las condiciones para no perder campos de
/// `benchmark-multimedia` aditivos.
public enum ValorBenchmarkJSON: Codable, Sendable, Equatable {
    case nulo
    case booleano(Bool)
    case numero(Double)
    case texto(String)
    case lista([ValorBenchmarkJSON])
    case objeto([String: ValorBenchmarkJSON])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .nulo; return }
        if let valor = try? c.decode(Bool.self) { self = .booleano(valor); return }
        if let valor = try? c.decode(Double.self) { self = .numero(valor); return }
        if let valor = try? c.decode(String.self) { self = .texto(valor); return }
        if let valor = try? c.decode([ValorBenchmarkJSON].self) { self = .lista(valor); return }
        if let valor = try? c.decode([String: ValorBenchmarkJSON].self) { self = .objeto(valor); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Valor de benchmark no reconocido")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .nulo: try c.encodeNil()
        case .booleano(let valor): try c.encode(valor)
        case .numero(let valor): try c.encode(valor)
        case .texto(let valor): try c.encode(valor)
        case .lista(let valor): try c.encode(valor)
        case .objeto(let valor): try c.encode(valor)
        }
    }

    public var textoLegible: String {
        switch self {
        case .nulo: TextosZona02e.t("barra.memoria.presion.sin-dato")
        case .booleano(let valor): valor ? TextosZona02e.t("core.b26-benchmarks-multimedia.si") : "No"
        case .numero(let valor): FormatoNumeros.numero(valor)
        case .texto(let valor): valor
        case .lista(let valores): valores.map(\.textoLegible).joined(separator: ", ")
        case .objeto(let valores):
            valores.keys.sorted().compactMap { clave in
                valores[clave].map { "\(clave): \($0.textoLegible)" }
            }.joined(separator: ", ")
        }
    }

    public var texto: String? {
        guard case .texto(let valor) = self else { return nil }
        return valor
    }
}

/// Objeto de condiciones extensible; la identidad de serie siempre usa la clave de
/// `benchmark-multimedia` completa.
public struct CondicionesMedidaMultimedia: Codable, Sendable, Equatable {
    public let valores: [String: ValorBenchmarkJSON]

    public init(from decoder: Decoder) throws {
        valores = try decoder.singleValueContainer().decode([String: ValorBenchmarkJSON].self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(valores)
    }

    public func texto(_ campo: String) -> String? {
        guard let valor = valores[campo], valor != .nulo else { return nil }
        switch valor {
        case .texto(let texto) where texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            return nil
        case .lista(let elementos) where elementos.isEmpty:
            return TextosZona02e.t("core.b26-benchmarks-multimedia.ninguno")
        case .objeto(let elementos) where elementos.isEmpty:
            return nil
        default:
            return valor.textoLegible
        }
    }

    public var modelo: String? { valores["modelo"]?.texto }
    public var motor: String? { valores["motor"]?.texto }
    public var chip: String? { texto("chip") }
    public var macos: String? { texto("macos") }
    public var ramGib: Double? {
        guard case .numero(let valor)? = valores["ram_gib"] else { return nil }
        return valor
    }
}

public struct UnidadMetricaBenchmarkMultimedia: Codable, Sendable, Equatable {
    public let unidad: String
    public let mejor: String?
}

public struct MedidaBenchmarkMultimedia: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let fecha: String
    public let modalidad: ModalidadBenchmarkMultimedia
    public let origen: String
    public let jobId: String?
    public let condiciones: CondicionesMedidaMultimedia
    public let cache: [String: ValorBenchmarkJSON]
    public let estadoTermico: ValorBenchmarkJSON?
    public let metricas: [String: Double?]
    public let sinDato: [String]
    public let claveComparacion: String

    private enum CodingKeys: String, CodingKey {
        case id, fecha, modalidad, origen, condiciones, cache, metricas
        case jobId = "job_id"
        case estadoTermico = "estado_termico"
        case sinDato = "sin_dato"
        case claveComparacion = "clave_comparacion"
    }

    public func valor(_ metrica: String) -> Double? { metricas[metrica] ?? nil }
}

public struct SerieMedidaMultimedia: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(modalidad.rawValue)|\(claveComparacion)" }

    public let claveComparacion: String
    public let modalidad: ModalidadBenchmarkMultimedia
    public let condiciones: CondicionesMedidaMultimedia
    public let metrica: String
    public let unidad: String
    public let mejor: String?
    public let n: Int
    public let nConDato: Int
    public let mediana: Double?
    public let minimo: Double?
    public let maximo: Double?
    public let ultima: String
    public let medidas: [String]

    private enum CodingKeys: String, CodingKey {
        case modalidad, condiciones, metrica, unidad, mejor, n, mediana, minimo, maximo, ultima, medidas
        case claveComparacion = "clave_comparacion"
        case nConDato = "n_con_dato"
    }
}

public struct RespuestaMedidaMultimedia: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String
    public let unidades: [String: UnidadMetricaBenchmarkMultimedia]
    public let metricasPorModalidad: [String: [String]]
    public let principal: [String: String]
    public let medidas: [MedidaBenchmarkMultimedia]
    public let series: [SerieMedidaMultimedia]
    public let truncado: Bool
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case capturado, unidades, principal, medidas, series, truncado, error
        case versionContrato = "version_contrato"
        case metricasPorModalidad = "metricas_por_modalidad"
    }

    public func medidas(modalidad: ModalidadBenchmarkMultimedia, modelo: String? = nil) -> [MedidaBenchmarkMultimedia] {
        medidas.filter { medida in
            medida.modalidad == modalidad && (modelo == nil || medida.condiciones.modelo == modelo)
        }
    }

    /// Conserva cada clave de `benchmark-multimedia`: nunca mezcla grupos aunque
    /// compartan modelo o nombre.
    public func series(modalidad: ModalidadBenchmarkMultimedia, modelo: String? = nil) -> [SerieMedidaMultimedia] {
        series.filter { serie in
            serie.modalidad == modalidad && (modelo == nil || serie.condiciones.modelo == modelo)
        }
    }
}

/// Entrada exacta de `benchmark-multimedia ejecutar --json-stdin`.
public struct EntradaBenchmarkMultimedia: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modalidad: ModalidadBenchmarkMultimedia
    public let modelo: String
    public let repeticiones: Int?
    /// Motor efectivo elegido; sin él, el backend elige la plantilla del modelo.
    public let motor: String?
    /// Versión instalada que la persona eligió; el backend la comprueba.
    public let motorVersion: String?
    public let pasos: Int?
    /// «Ancho x alto», p. ej. «1024x1024».
    public let resolucion: String?
    /// Generaciones simultáneas (1...4); el backend limita cada una con su guardia.
    public let concurrencia: Int?
    public let confirmacion: DatosConfirmacionHuella?

    public init(modalidad: ModalidadBenchmarkMultimedia, modelo: String, repeticiones: Int? = nil,
                motor: String? = nil, motorVersion: String? = nil, pasos: Int? = nil,
                resolucion: String? = nil, concurrencia: Int? = nil,
                confirmacion: DatosConfirmacionHuella? = nil) {
        self.modalidad = modalidad
        self.modelo = modelo
        self.repeticiones = repeticiones
        self.motor = motor?.isEmpty == true ? nil : motor
        self.motorVersion = motorVersion?.isEmpty == true ? nil : motorVersion
        self.pasos = pasos
        self.resolucion = resolucion?.isEmpty == true ? nil : resolucion
        self.concurrencia = concurrencia
        self.confirmacion = confirmacion
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case modalidad, modelo, repeticiones, motor, pasos, resolucion, concurrencia, confirmacion
        case motorVersion = "motor_version"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(versionContrato, forKey: .versionContrato)
        try c.encode(modalidad, forKey: .modalidad)
        try c.encode(modelo, forKey: .modelo)
        try c.encodeIfPresent(repeticiones, forKey: .repeticiones)
        try c.encodeIfPresent(motor, forKey: .motor)
        try c.encodeIfPresent(motorVersion, forKey: .motorVersion)
        try c.encodeIfPresent(pasos, forKey: .pasos)
        try c.encodeIfPresent(resolucion, forKey: .resolucion)
        try c.encodeIfPresent(concurrencia, forKey: .concurrencia)
        try c.encodeIfPresent(confirmacion, forKey: .confirmacion)
    }

    public func datosJSON() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }
}

/// Preparación o aceptación de una medida estándar. El campo `peticion` del backend se ignora deliberadamente.
public struct RespuestaPrepararBenchmarkMultimedia: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let repeticiones: Int?
    public let efectos: [String]
    public let confirmacion: DatosConfirmacionHuella?
    public let jobId: String?
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case estado, repeticiones, efectos, confirmacion, error
        case versionContrato = "version_contrato"
        case jobId = "job_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = try c.decode(String.self, forKey: .estado)
        repeticiones = try c.decodeIfPresent(Int.self, forKey: .repeticiones)
        efectos = (try? c.decodeIfPresent([String].self, forKey: .efectos)) ?? []
        confirmacion = try? c.decodeIfPresent(DatosConfirmacionHuella.self, forKey: .confirmacion)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}

/// Estado de `trabajo` del padre de `benchmark-multimedia`. No obliga a `red`/`propagacion`: el
/// despachador multimedia no los publica.
public struct EstadoTrabajoBenchmarkMultimedia: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String
    public let tipo: String
    public let estado: EstadoTrabajo
    public let paso: String?
    public let progreso: ProgresoTrabajo?
    public let hijos: [String]
    public let cancelable: Bool
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case tipo, estado, paso, progreso, hijos, cancelable, error
        case versionContrato = "version_contrato"
        case jobId = "job_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        jobId = try c.decode(String.self, forKey: .jobId)
        tipo = try c.decode(String.self, forKey: .tipo)
        estado = try c.decode(EstadoTrabajo.self, forKey: .estado)
        paso = try c.decodeIfPresent(String.self, forKey: .paso)
        progreso = try? c.decodeIfPresent(ProgresoTrabajo.self, forKey: .progreso)
        hijos = (try? c.decodeIfPresent([String].self, forKey: .hijos)) ?? []
        cancelable = (try? c.decodeIfPresent(Bool.self, forKey: .cancelable)) ?? false
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}
