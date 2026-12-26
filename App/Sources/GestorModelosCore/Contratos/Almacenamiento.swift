//
//  Almacenamiento.swift — contrato real de `modelos-control almacenamiento --json`
//
//  Esquema canónico: el que publica `almacenamiento --json`. SOLO LECTURA: la
//  propuesta de limpieza es informativa; este DTO no ofrece ninguna orden de borrado.
//  Los tamaños son espacio asignado y los clones APFS cuentan enteros en cada sitio:
//  la app lo advierte, no lo corrige.
//
//  En error (`no_montado`) el productor emite solo `version_contrato`, `estado`
//  y `error`: el resto de claves son opcionales a la entrada.
//

import Foundation

/// Quién nombra una carpeta, repo o modelo: el catálogo (modelo/motor/campo) o
/// la configuración de otro servicio (consumidor). Nunca credenciales.
public struct ConsumidorAlmacenamiento: Codable, Sendable, Equatable {
    public let modelo: String?
    public let motor: String?
    public let campo: String?
    public let consumidor: String?

    public var etiqueta: String {
        if let modelo {
            return ([modelo, motor, campo] as [String?]).compactMap { $0 }.joined(separator: " · ")
        }
        return consumidor ?? TextosZona02e.t("barra.modelo.sin-dato")
    }
}

/// Revisión de un repo de Hugging Face y si el catálogo la sigue usando.
public struct RevisionAlmacenamiento: Codable, Sendable, Equatable {
    public let revision: String
    public let enUso: Bool

    public enum CodingKeys: String, CodingKey { case revision; case enUso = "en_uso" }

    public var etiqueta: String {
        "\(String(revision.prefix(10))) · \(enUso ? TextosZona02e.t("core.almacenamiento.uso") : "antigua")"
    }
}

/// Elemento informado de carpetas, repos HF, modelos, packs y Ollama.
///Las variedades no comparten todas las claves: se decodifican de forma tolerante.
public struct EntradaAlmacenamiento: Codable, Sendable, Equatable, Identifiable {
    public let nombre: String?
    public let repo: String?
    public let ruta: String
    public let tipo: String?
    public let bytes: Int64
    public let archivos: Int?
    public let capas: Int?
    public let modificado: String?
    public let manifiesto: String?
    public let revisiones: [RevisionAlmacenamiento]?
    public let usadoPor: [ConsumidorAlmacenamiento]
    public let huerfano: Bool?
    /// De qué tipo es; nil si no se sabe, y entonces `queEs` lo explica. `clase` «datos»: es de Brida y no son modelos.
    public let modalidad: String?
    public let queEs: String?
    public let clase: String?

    public enum CodingKeys: String, CodingKey {
        case nombre, repo, ruta, tipo, bytes, archivos, capas, modificado, manifiesto, revisiones, huerfano, modalidad, clase
        case usadoPor = "usado_por", queEs = "que_es"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nombre = try c.decodeIfPresent(String.self, forKey: .nombre)
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        tipo = try c.decodeIfPresent(String.self, forKey: .tipo)
        bytes = try c.decode(Int64.self, forKey: .bytes)
        archivos = try c.decodeIfPresent(Int.self, forKey: .archivos)
        capas = try c.decodeIfPresent(Int.self, forKey: .capas)
        modificado = try c.decodeIfPresent(String.self, forKey: .modificado)
        manifiesto = try c.decodeIfPresent(String.self, forKey: .manifiesto)
        // Ollama no informa de `ruta`: su procedencia es el manifiesto.
        ruta = try c.decodeIfPresent(String.self, forKey: .ruta) ?? manifiesto ?? ""
        revisiones = try c.decodeIfPresent([RevisionAlmacenamiento].self, forKey: .revisiones)
        usadoPor = try c.decodeIfPresent([ConsumidorAlmacenamiento].self, forKey: .usadoPor) ?? []
        huerfano = try c.decodeIfPresent(Bool.self, forKey: .huerfano)
        modalidad = try c.decodeIfPresent(String.self, forKey: .modalidad)
        queEs = try c.decodeIfPresent(String.self, forKey: .queEs)
        clase = try c.decodeIfPresent(String.self, forKey: .clase)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(nombre, forKey: .nombre)
        try c.encodeIfPresent(repo, forKey: .repo)
        try c.encode(ruta, forKey: .ruta)
        try c.encodeIfPresent(tipo, forKey: .tipo)
        try c.encode(bytes, forKey: .bytes)
        try c.encodeIfPresent(archivos, forKey: .archivos)
        try c.encodeIfPresent(capas, forKey: .capas)
        try c.encodeIfPresent(modificado, forKey: .modificado)
        try c.encodeIfPresent(manifiesto, forKey: .manifiesto)
        try c.encodeIfPresent(revisiones, forKey: .revisiones)
        try c.encode(usadoPor, forKey: .usadoPor)
        try c.encodeIfPresent(huerfano, forKey: .huerfano)
        try c.encodeIfPresent(modalidad, forKey: .modalidad)
        try c.encodeIfPresent(queEs, forKey: .queEs)
        try c.encodeIfPresent(clase, forKey: .clase)
    }

    /// La ruta: el mismo repositorio puede estar en dos bibliotecas.
    public var id: String { ruta }
    public var titulo: String { repo ?? nombre ?? (ruta as NSString).lastPathComponent }
    public var esHuerfano: Bool { huerfano ?? false }
}

/// Peso del que nadie informa que lo usa (solo ruta, tipo y tamaño).
public struct HuerfanoAlmacenamiento: Codable, Sendable, Equatable, Identifiable {
    public let tipo: String
    public let ruta: String
    public let bytes: Int64
    public var id: String { ruta }
}

/// Candidato informativo a limpieza. Nunca se ejecuta desde esta pantalla.
public struct ElementoLimpieza: Codable, Sendable, Equatable, Identifiable {
    public let ruta: String
    public let bytes: Int64
    public let tipo: String
    public let motivo: String
    public let riesgo: String
    public var id: String { ruta }
}

public struct PropuestaLimpieza: Codable, Sendable, Equatable {
    public let soloInformativa: Bool
    public let bytesRecuperables: Int64
    public let nota: String
    public let elementos: [ElementoLimpieza]

    public enum CodingKeys: String, CodingKey {
        case nota, elementos
        case soloInformativa = "solo_informativa"
        case bytesRecuperables = "bytes_recuperables"
    }
}

public struct VolumenAlmacenamiento: Codable, Sendable, Equatable {
    public let ruta: String
    public let montado: Bool
    public let sistema: String
    public let totalBytes: Int64
    public let libreBytes: Int64
    public let usadoBytes: Int64

    public enum CodingKeys: String, CodingKey {
        case ruta, montado, sistema
        case totalBytes = "total_bytes", libreBytes = "libre_bytes", usadoBytes = "usado_bytes"
    }

    /// El espacio de ahora si está montado; si no, el de esta lectura.
    public var espacio: EspacioDisco {
        (montado ? EspacioDisco.ahora(en: ruta) : nil) ?? EspacioDisco(libreBytes: libreBytes, totalBytes: totalBytes)
    }
}

public struct LimitesAlmacenamiento: Codable, Sendable, Equatable {
    public let tamanos: String
    public let consumidores: String
    public let duracionS: Double

    public enum CodingKeys: String, CodingKey {
        case tamanos, consumidores
        case duracionS = "duracion_s"
    }
}

public struct RecalculoAlmacenamiento: Codable, Sendable, Equatable {
    public let jobId: String

    enum CodingKeys: String, CodingKey { case jobId = "job_id" }
}

/// Respuesta completa del verbo de solo lectura. `calculado` es ISO-8601 del
/// productor: la frescura nunca se inventa con la hora de la app.
public struct RespuestaAlmacenamiento: Codable, Sendable, Equatable, EnvolventeConError {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let calculado: String?
    public let volumen: VolumenAlmacenamiento?
    public let raiz: String?
    public let carpetas: [EntradaAlmacenamiento]
    public let huggingface: [EntradaAlmacenamiento]
    public let modelos: [EntradaAlmacenamiento]
    public let packs: [EntradaAlmacenamiento]
    public let ollama: [EntradaAlmacenamiento]
    public let huerfanos: [HuerfanoAlmacenamiento]
    public let propuestaLimpieza: PropuestaLimpieza?
    public let limites: LimitesAlmacenamiento?
    /// El recálculo que el servicio tiene en marcha: lo de esta respuesta es de la vez anterior o aún no hay nada.
    public let trabajo: RecalculoAlmacenamiento?

    /// Aún no hay ninguna lectura del disco que enseñar.
    public var sinCalcular: Bool { estado == "calculando" }

    public enum CodingKeys: String, CodingKey {
        case estado, error, calculado, volumen, raiz, carpetas, huggingface, modelos, packs, ollama, huerfanos, limites, trabajo
        case versionContrato = "version_contrato"
        case propuestaLimpieza = "propuesta_limpieza"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = try c.decode(String.self, forKey: .estado)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        calculado = try c.decodeIfPresent(String.self, forKey: .calculado)
        volumen = try c.decodeIfPresent(VolumenAlmacenamiento.self, forKey: .volumen)
        raiz = try c.decodeIfPresent(String.self, forKey: .raiz)
        carpetas = try c.decodeIfPresent([EntradaAlmacenamiento].self, forKey: .carpetas) ?? []
        huggingface = try c.decodeIfPresent([EntradaAlmacenamiento].self, forKey: .huggingface) ?? []
        modelos = try c.decodeIfPresent([EntradaAlmacenamiento].self, forKey: .modelos) ?? []
        packs = try c.decodeIfPresent([EntradaAlmacenamiento].self, forKey: .packs) ?? []
        ollama = try c.decodeIfPresent([EntradaAlmacenamiento].self, forKey: .ollama) ?? []
        huerfanos = try c.decodeIfPresent([HuerfanoAlmacenamiento].self, forKey: .huerfanos) ?? []
        propuestaLimpieza = try c.decodeIfPresent(PropuestaLimpieza.self, forKey: .propuestaLimpieza)
        limites = try c.decodeIfPresent(LimitesAlmacenamiento.self, forKey: .limites)
        trabajo = try c.decodeIfPresent(RecalculoAlmacenamiento.self, forKey: .trabajo)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(versionContrato, forKey: .versionContrato)
        try c.encode(estado, forKey: .estado)
        try c.encode(error, forKey: .error)
        try c.encodeIfPresent(calculado, forKey: .calculado)
        try c.encodeIfPresent(volumen, forKey: .volumen)
        try c.encodeIfPresent(raiz, forKey: .raiz)
        try c.encode(carpetas, forKey: .carpetas)
        try c.encode(huggingface, forKey: .huggingface)
        try c.encode(modelos, forKey: .modelos)
        try c.encode(packs, forKey: .packs)
        try c.encode(ollama, forKey: .ollama)
        try c.encode(huerfanos, forKey: .huerfanos)
        try c.encodeIfPresent(propuestaLimpieza, forKey: .propuestaLimpieza)
        try c.encodeIfPresent(limites, forKey: .limites)
        try c.encodeIfPresent(trabajo, forKey: .trabajo)
    }

    /// Todas las carpetas con pesos que el backend identifica como en uso o huérfanas.
    public var pesos: [EntradaAlmacenamiento] { huggingface + modelos + packs + ollama }
}
