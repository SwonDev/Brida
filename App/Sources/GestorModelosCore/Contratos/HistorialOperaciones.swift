//
//  HistorialOperaciones.swift — historial unificado de operaciones · contrato
//  `historial-operaciones`
//
//  Contrato real publicado por `historial-operaciones --json` (solo
//  lectura): una lista de entradas con tipo, resultado, fuente y enlace
//  a trabajo. Reversibilidad solo existe para ajustes y migraciones;
//  el flag `reversible` es `null` en las operaciones existentes hoy.
//
//  Decodificación tolerante (Test-7): claves ausentes o nulos conservan nil; nunca
//  invalidan el sobre. Solo un sobre roto lanza.

import Foundation

/// Entradas publicadas por una fuente del historial (`trabajos`, `medidas`,
/// `pruebas`, `ajustes`, `autopiloto`). Ausentes cuando la fuente falla:
/// conservamos `error` y trabajamos con lo que llegué.
public struct FuenteHistorialOperaciones: Codable, Sendable, Equatable {
    public let entradas: Int
    public let error: String?

    enum Claves: String, CodingKey { case entradas, error }

    public init(entradas: Int, error: String? = nil) {
        self.entradas = entradas
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: Claves.self)
        entradas = (try? contenedor.decodeIfPresent(Int.self, forKey: .entradas)) ?? 0
        error = try? contenedor.decodeIfPresent(String.self, forKey: .error) ?? nil
    }
}

/// Campos estructurados de una generación: lo que `detalle` apunta en texto,
/// descompuesto. Ausentes en entradas antiguas o de otros tipos: la app cae al texto.
public struct DetalleGeneracionEstructurado: Codable, Sendable, Equatable {
    public let motor: String?
    public let modelo: String?
    public let duracionS: Double?
    public let salidas: Int?
    public let estado: String?

    enum Claves: String, CodingKey {
        case motor, modelo, salidas, estado
        case duracionS = "duracion_s"
    }

    public init(motor: String? = nil, modelo: String? = nil, duracionS: Double? = nil,
                salidas: Int? = nil, estado: String? = nil) {
        self.motor = motor
        self.modelo = modelo
        self.duracionS = duracionS
        self.salidas = salidas
        self.estado = estado
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        motor = try? c.decodeIfPresent(String.self, forKey: .motor) ?? nil
        modelo = try? c.decodeIfPresent(String.self, forKey: .modelo) ?? nil
        duracionS = try? c.decodeIfPresent(Double.self, forKey: .duracionS) ?? nil
        salidas = try? c.decodeIfPresent(Int.self, forKey: .salidas) ?? nil
        estado = try? c.decodeIfPresent(String.self, forKey: .estado) ?? nil
    }

    /// Explícito: la clave del backend es `duracion_s`, no el nombre de la propiedad.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Claves.self)
        try c.encodeIfPresent(motor, forKey: .motor)
        try c.encodeIfPresent(modelo, forKey: .modelo)
        try c.encodeIfPresent(duracionS, forKey: .duracionS)
        try c.encodeIfPresent(salidas, forKey: .salidas)
        try c.encodeIfPresent(estado, forKey: .estado)
    }
}

/// Una operación del historial. `tipo`/`resultado` son strings tal cual del
/// backend; el mapeo a etiqueta visible vive en la app.
public struct EntradaHistorialOperaciones: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let fecha: String?
    public let tipo: String
    public let titulo: String
    /// Qué pasó, a qué y cómo acabó, en una frase; `nil` con un servicio anterior.
    public let frase: String?
    public let objeto: String?
    public let resultado: String
    public let jobId: String?
    public let fuente: String
    public let detalle: String?
    /// Campos estructurados de la generación; nil o vacío → la app cae al texto.
    public let detalleEstructurado: DetalleGeneracionEstructurado?
    /// Contrato antiguo: booleano; el actual: objeto con verbo y argumentos
    /// seguros.
    public let reversibilidad: ReversionHistorial?
    private let reversibleDeclarado: Bool?

    public var reversible: Bool? {
        if let reversibleDeclarado { return reversibleDeclarado }
        guard let reversibilidad else { return nil }
        return reversibilidad.estado?.lowercased() == "no_disponible" ? false : true
    }

    enum Claves: String, CodingKey {
        case id, fecha, tipo, titulo, frase, objeto, resultado, fuente, detalle, reversible
        case jobId = "job_id"
        case detalleEstructurado = "detalle_estructurado"
    }

    public init(id: String, fecha: String? = nil, tipo: String, titulo: String, frase: String? = nil, objeto: String? = nil,
                resultado: String, jobId: String? = nil, fuente: String, detalle: String? = nil,
                detalleEstructurado: DetalleGeneracionEstructurado? = nil,
                reversible: Bool? = nil, reversibilidad: ReversionHistorial? = nil) {
        self.id = id
        self.fecha = fecha
        self.tipo = tipo
        self.titulo = titulo
        self.frase = frase
        self.objeto = objeto
        self.resultado = resultado
        self.jobId = jobId
        self.fuente = fuente
        self.detalle = detalle
        self.detalleEstructurado = detalleEstructurado
        self.reversibleDeclarado = reversible
        self.reversibilidad = reversibilidad
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        id = try c.decode(String.self, forKey: .id)
        fecha = try? c.decodeIfPresent(String.self, forKey: .fecha) ?? nil
        tipo = try c.decode(String.self, forKey: .tipo)
        titulo = try c.decode(String.self, forKey: .titulo)
        frase = try c.decodeIfPresent(String.self, forKey: .frase)
        objeto = try? c.decodeIfPresent(String.self, forKey: .objeto) ?? nil
        resultado = try c.decode(String.self, forKey: .resultado)
        fuente = try c.decode(String.self, forKey: .fuente)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId) ?? nil
        detalle = try? c.decodeIfPresent(String.self, forKey: .detalle) ?? nil
        detalleEstructurado = try? c.decodeIfPresent(DetalleGeneracionEstructurado.self, forKey: .detalleEstructurado) ?? nil
        reversibleDeclarado = try? c.decodeIfPresent(Bool.self, forKey: .reversible) ?? nil
        reversibilidad = try? c.decodeIfPresent(ReversionHistorial.self, forKey: .reversible) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Claves.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(fecha, forKey: .fecha)
        try c.encode(tipo, forKey: .tipo)
        try c.encode(titulo, forKey: .titulo)
        try c.encodeIfPresent(frase, forKey: .frase)
        try c.encodeIfPresent(objeto, forKey: .objeto)
        try c.encode(resultado, forKey: .resultado)
        try c.encodeIfPresent(jobId, forKey: .jobId)
        try c.encode(fuente, forKey: .fuente)
        try c.encodeIfPresent(detalle, forKey: .detalle)
        try c.encodeIfPresent(detalleEstructurado, forKey: .detalleEstructurado)
        if let reversibilidad {
            try c.encode(reversibilidad, forKey: .reversible)
        } else {
            try c.encodeIfPresent(reversibleDeclarado, forKey: .reversible)
        }
    }
}

/// `historial-operaciones --json`: respuesta de solo lectura.
public struct RespuestaHistorialOperaciones: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String?
    public let entradas: [EntradaHistorialOperaciones]
    public let fuentes: [String: FuenteHistorialOperaciones]
    public let truncado: Bool
    public let error: ErrorContrato?

    enum Claves: String, CodingKey {
        case versionContrato = "version_contrato"
        case capturado, entradas, fuentes, truncado, error
    }

    public init(versionContrato: VersionContrato, capturado: String? = nil,
                entradas: [EntradaHistorialOperaciones], fuentes: [String: FuenteHistorialOperaciones] = [:],
                truncado: Bool = false, error: ErrorContrato? = nil) {
        self.versionContrato = versionContrato
        self.capturado = capturado
        self.entradas = entradas
        self.fuentes = fuentes
        self.truncado = truncado
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        capturado = try? c.decodeIfPresent(String.self, forKey: .capturado) ?? nil
        entradas = (try? c.decodeIfPresent([EntradaHistorialOperaciones].self, forKey: .entradas)) ?? []
        fuentes = (try? c.decodeIfPresent([String: FuenteHistorialOperaciones].self, forKey: .fuentes)) ?? [:]
        truncado = (try? c.decodeIfPresent(Bool.self, forKey: .truncado)) ?? false
        error = try? c.decodeIfPresent(ErrorContrato.self, forKey: .error) ?? nil
    }
}
