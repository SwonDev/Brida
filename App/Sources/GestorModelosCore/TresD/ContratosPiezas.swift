//
//  ContratosPiezas.swift — «Construir con piezas»: lo que se pide, cómo va y sus versiones
//
//  Espejo de `backend/gestor_modelos/generar_construccion.py`. Es una generación 3D más (`generar`, `trabajo estado`,
//  guardar, Galería) con versiones, y con tres órdenes propias: quedarse con la mejor, volver a otra y exportar.
//

import Foundation

/// Una versión del objeto: lo que compiló, sus archivos y lo que el modelo quiso arreglar con ella.
public struct VersionPiezas: Decodable, Sendable, Equatable, Identifiable {
    public let numero: Int
    public let segundos: Double
    public let piezas: Int
    public let cerradas: Int
    public let triangulos: Int
    /// Sentencias que no compilaron: esas piezas no están.
    public let faltan: Int
    /// Piezas que no tocan nada que llegue al suelo.
    public let sueltas: Int
    public let sirve: Bool
    /// Superó a la mejor que había cuando se hizo.
    public let gana: Bool
    public let cambios: [String]
    public let malla: String?
    public let imagen: String?

    public var id: Int { numero }

    private enum CodingKeys: String, CodingKey {
        case numero, segundos, piezas, cerradas, triangulos, faltan, sueltas, sirve, gana, cambios, malla, imagen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        numero = try c.decode(Int.self, forKey: .numero)
        segundos = c.tolerante(Double.self, .segundos) ?? 0
        piezas = c.tolerante(Int.self, .piezas) ?? 0
        cerradas = c.tolerante(Int.self, .cerradas) ?? 0
        triangulos = c.tolerante(Int.self, .triangulos) ?? 0
        faltan = c.tolerante(Int.self, .faltan) ?? 0
        sueltas = c.tolerante(Int.self, .sueltas) ?? 0
        sirve = c.tolerante(Bool.self, .sirve) ?? false
        gana = c.tolerante(Bool.self, .gana) ?? false
        cambios = c.tolerante([String].self, .cambios) ?? []
        malla = c.tolerante(String.self, .malla)
        imagen = c.tolerante(String.self, .imagen)
    }
}

/// Cómo va una construcción, y con qué se quedó.
public struct ConstruccionPiezas: Decodable, Sendable, Equatable {
    public enum Fase: String, Sendable, Equatable {
        case encendiendo, escribiendo, compilando, corrigiendo, mirando, comparando, terminado
    }

    public enum Motivo: String, Sendable, Equatable {
        case vueltas, tiempo, conforme, parada, fallo
        case noMejora = "no_mejora"
    }

    public let fase: Fase
    public let vuelta: Int
    public let vueltas: Int
    /// Las piezas que lleva escritas, mientras escribe.
    public let piezas: Int
    public let elegida: Int?
    public let motivo: Motivo?
    /// Lo que lleva escrito, dibujado. Falta entre una respuesta y otra.
    public let vivo: String?
    public let versiones: [VersionPiezas]
    public let empezada: Date?
    /// Con cuántas imágenes se pidió, y las que siguen en su sitio.
    public let conImagenes: Int
    public let imagenes: [String]

    private enum CodingKeys: String, CodingKey {
        case fase, vuelta, vueltas, piezas, elegida, motivo, vivo, versiones, empezada, imagenes
        case conImagenes = "con_imagenes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fase = c.tolerante(String.self, .fase).flatMap(Fase.init) ?? .escribiendo
        vuelta = c.tolerante(Int.self, .vuelta) ?? 0
        vueltas = c.tolerante(Int.self, .vueltas) ?? 0
        piezas = c.tolerante(Int.self, .piezas) ?? 0
        elegida = c.tolerante(Int.self, .elegida)
        motivo = c.tolerante(String.self, .motivo).flatMap(Motivo.init)
        vivo = c.tolerante(String.self, .vivo)
        versiones = c.tolerante([VersionPiezas].self, .versiones) ?? []
        empezada = c.tolerante(Double.self, .empezada).map(Date.init(timeIntervalSince1970:))
        conImagenes = c.tolerante(Int.self, .conImagenes) ?? 0
        imagenes = c.tolerante([String].self, .imagenes) ?? []
    }

    public var utiles: [VersionPiezas] { versiones.filter { $0.sirve && $0.malla != nil } }
    public var mejor: VersionPiezas? { utiles.first { $0.numero == elegida } }
}

/// La versión de la que parte un cambio.
public struct PartidaPiezas: Codable, Sendable, Equatable {
    public let jobId: String
    public let version: Int

    private enum CodingKeys: String, CodingKey { case version; case jobId = "job_id" }

    public init(jobId: String, version: Int) { self.jobId = jobId; self.version = version }
}

/// Lo que se pide a `generar` para construir o cambiar un objeto. Sin `modelo`, lo elige Brida.
public struct EntradaPiezas: Encodable, Sendable, Equatable {
    public static let modo = "piezas"
    /// Las imágenes que admite un encargo, con el nombre de cada hueco.
    public static let roles = ["imagen", "imagen_2", "imagen_3", "imagen_4", "imagen_5"]

    public let prompt: String
    public let modelo: String?
    public let imagenes: [String]
    public let vueltas: Int
    public let minutos: Int
    public let partida: PartidaPiezas?
    public let efimero: Bool

    public init(prompt: String, modelo: String?, imagenes: [String], vueltas: Int, minutos: Int, partida: PartidaPiezas?, efimero: Bool) {
        self.prompt = prompt; self.modelo = modelo; self.imagenes = imagenes
        self.vueltas = vueltas; self.minutos = minutos; self.partida = partida; self.efimero = efimero
    }

    private enum CodingKeys: String, CodingKey {
        case tipo, modo, plantilla, modelo, prompt, parametros, entradas, partida, efimero
        case versionContrato = "version_contrato"
        case motorId = "motor_id"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .versionContrato)
        try c.encode("3d", forKey: .tipo)
        try c.encode(Self.modo, forKey: .modo)
        try c.encode("sculta", forKey: .motorId)
        try c.encode(EntradaPlantilla3D(id: "sculta-piezas", version: 1), forKey: .plantilla)
        try c.encodeIfPresent(modelo.map { ["id": $0] }, forKey: .modelo)
        try c.encode(prompt, forKey: .prompt)
        try c.encode(["vueltas": vueltas, "minutos": minutos], forKey: .parametros)
        try c.encode(zip(Self.roles, imagenes).map { EntradaArchivo3D(rol: $0, ruta: $1) }, forKey: .entradas)
        try c.encodeIfPresent(partida, forKey: .partida)
        try c.encode(efimero, forKey: .efimero)
    }
}

/// Los formatos en los que se guarda un objeto construido por piezas, para qué sirve cada uno en su orden.
public enum FormatoPiezas: String, CaseIterable, Sendable, Identifiable {
    case glb, usdz, obj, stl, tresMF = "3mf", step, ply
    public var id: String { rawValue }
    public var nombre: String { rawValue.uppercased() }
}

public struct RespuestaExportarPiezas: Decodable, Sendable, Equatable {
    public let ruta: String?
    public let bytes: Int?
}

private struct PeticionPiezas: Encodable {
    let versionContrato = 1
    let jobId: String
    var version: Int?
    var formato: String?

    private enum CodingKeys: String, CodingKey {
        case version, formato
        case versionContrato = "version_contrato"
        case jobId = "job_id"
    }
}

extension BackendCliente {
    public func construirPiezas(_ entrada: EntradaPiezas) async throws -> RespuestaGenerar3D {
        try await pedir3D(.generar, entrada)
    }

    /// Deja de mejorar el objeto y se queda con la mejor versión hasta ahora.
    public func quedarsePiezas(jobId: String) async throws -> Estado3D {
        try await pedir3D(.generarQuedarse, PeticionPiezas(jobId: jobId))
    }

    public func elegirVersionPiezas(jobId: String, version: Int) async throws -> Estado3D {
        try await pedir3D(.generarVersion, PeticionPiezas(jobId: jobId, version: version))
    }

    /// Un objeto ya hecho, con sus versiones: sirve también para el que se guardó hace tiempo.
    public func abrirPiezas(jobId: String) async throws -> Estado3D {
        try await pedir3D(.generarVersion, PeticionPiezas(jobId: jobId))
    }

    public func exportarPiezas(jobId: String, version: Int?, formato: FormatoPiezas) async throws -> RespuestaExportarPiezas {
        try await pedir3D(.generarExportar, PeticionPiezas(jobId: jobId, version: version, formato: formato.rawValue))
    }
}
