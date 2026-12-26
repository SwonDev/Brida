//
//  DocumentosContratos.swift — contratos del verbo `documentos`
//
//  Refleja exactamente las formas JSON de `~/.local/lib/gestor_modelos/documentos.py`
//  despachadas por `app_api.py`. Un `estado: "error"` (p. ej. EmbeddingGemma no
//  disponible con código `servicio`) se decodifica como dato válido.
//

import Foundation

// MARK: - Entradas por stdin

public struct EntradaCrearDocumentos: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let rutas: [String]
    /// Direcciones http/https; se indexan junto a (o en lugar de) las rutas.
    public let urls: [String]
    public let nombre: String?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case rutas, urls, nombre
    }

    public init(rutas: [String], urls: [String] = [], nombre: String? = nil) {
        self.versionContrato = 1
        self.rutas = rutas
        self.urls = urls
        self.nombre = nombre
    }

    public func datosJSON() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

public struct EntradaConsultarDocumentos: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let consulta: String
    public let k: Int

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case consulta, k
    }

    public init(consulta: String, k: Int = 5) {
        self.versionContrato = 1
        self.consulta = consulta
        self.k = k
    }

    public func datosJSON() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

// MARK: - Estructuras compartidas

public struct ConteoArchivosDocumentos: Codable, Sendable, Equatable {
    public let total: Int
    public let indexados: Int
    public let conError: Int
    public let fragmentos: Int

    public enum CodingKeys: String, CodingKey {
        case total, indexados, fragmentos
        case conError = "con_error"
    }

    public init(total: Int, indexados: Int, conError: Int, fragmentos: Int) {
        self.total = total
        self.indexados = indexados
        self.conError = conError
        self.fragmentos = fragmentos
    }
}

public struct ProgresoDocumentos: Codable, Sendable, Equatable {
    public let hechos: Int
    public let total: Int

    public init(hechos: Int, total: Int) {
        self.hechos = hechos
        self.total = total
    }

    public var fraccion: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(hechos) / Double(total)))
    }
}

public struct ErrorArchivoDocumentos: Codable, Sendable, Equatable, Identifiable {
    public let ruta: String
    public let codigo: String
    public let mensaje: String

    public var id: String { "\(ruta)|\(codigo)|\(mensaje)" }

    public init(ruta: String, codigo: String, mensaje: String) {
        self.ruta = ruta
        self.codigo = codigo
        self.mensaje = mensaje
    }
}

public struct ColeccionDocumentos: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let estado: String
    public let creado: String?
    public let actualizado: String?
    public let rutas: [String]
    /// Origen web de la colección; vacío en colecciones de archivos locales.
    public let urls: [String]
    public let archivos: ConteoArchivosDocumentos?

    public enum CodingKeys: String, CodingKey {
        case id, nombre, estado, creado, actualizado, rutas, urls, archivos
    }

    public init(id: String, nombre: String, estado: String,
                creado: String? = nil, actualizado: String? = nil,
                rutas: [String] = [], urls: [String] = [],
                archivos: ConteoArchivosDocumentos? = nil) {
        self.id = id
        self.nombre = nombre
        self.estado = estado
        self.creado = creado
        self.actualizado = actualizado
        self.rutas = rutas
        self.urls = urls
        self.archivos = archivos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        rutas = (try? c.decodeIfPresent([String].self, forKey: .rutas)) ?? []
        urls = (try? c.decodeIfPresent([String].self, forKey: .urls)) ?? []
        // El backend devuelve null cuando la colección no tiene nombre propio:
        // el arrastre y el Servicio crean sin pedir uno. Se muestra un nombre
        // derivado de sus archivos en vez de romper la lista entera.
        let propio = (try? c.decodeIfPresent(String.self, forKey: .nombre)) ?? nil
        nombre = propio.flatMap { $0.isEmpty ? nil : $0 } ?? Self.nombreSugerido(rutas: rutas, urls: urls)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "desconocido"
        creado = try? c.decodeIfPresent(String.self, forKey: .creado)
        actualizado = try? c.decodeIfPresent(String.self, forKey: .actualizado)
        archivos = try? c.decodeIfPresent(ConteoArchivosDocumentos.self, forKey: .archivos)
    }

    /// Nombre visible de una colección que el backend guardó sin nombre.
    public static func nombreSugerido(rutas: [String], urls: [String] = []) -> String {
        if let primera = rutas.first, !primera.isEmpty {
            let archivo = URL(fileURLWithPath: primera).lastPathComponent
            if !archivo.isEmpty {
                return rutas.count > 1 ? TextosZona02e.t("core.documentos-contratos.mas", archivo, rutas.count - 1) : archivo
            }
        }
        if let primera = urls.first, let host = URL(string: primera)?.host, !host.isEmpty {
            return urls.count > 1 ? TextosZona02e.t("core.documentos-contratos.mas", host, urls.count - 1) : host
        }
        return TextosZona02e.t("core.documentos-contratos.coleccion-documentos")
    }
}

public struct ResumenColeccionDocumentos: Codable, Sendable, Equatable {
    public let id: String
    public let nombre: String

    public init(id: String, nombre: String) {
        self.id = id
        self.nombre = nombre
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        let propio = (try? c.decodeIfPresent(String.self, forKey: .nombre)) ?? nil
        nombre = propio.flatMap { $0.isEmpty ? nil : $0 } ?? TextosZona02e.t("core.documentos-contratos.coleccion-documentos")
    }
}

public struct TrabajoDocumentos: Codable, Sendable, Equatable {
    public let id: String
    public let estado: String
    public let paso: String?

    public init(id: String, estado: String, paso: String? = nil) {
        self.id = id
        self.estado = estado
        self.paso = paso
    }
}

public struct FragmentoDocumento: Codable, Sendable, Equatable, Identifiable {
    public let archivo: String
    public let ruta: String
    /// Página web de origen; nil en fragmentos de archivos locales.
    public let url: String?
    public let tipo: String?
    public let pagina: Int?
    public let linea: Int?
    public let indice: Int?
    public let fragmento: String
    public let puntuacion: Double
    public let title: String?

    public var id: String {
        "\(ruta)|\(pagina ?? -1)|\(linea ?? -1)|\(indice ?? -1)"
    }

    public init(archivo: String, ruta: String, url: String? = nil, tipo: String? = nil,
                pagina: Int? = nil, linea: Int? = nil, indice: Int? = nil,
                fragmento: String, puntuacion: Double, title: String? = nil) {
        self.archivo = archivo
        self.ruta = ruta
        self.url = url
        self.tipo = tipo
        self.pagina = pagina
        self.linea = linea
        self.indice = indice
        self.fragmento = fragmento
        self.puntuacion = puntuacion
        self.title = title
    }
}

// MARK: - Respuestas

public struct RespuestaListarDocumentos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let colecciones: [ColeccionDocumentos]

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, colecciones
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 1
        estado = try c.decode(String.self, forKey: .estado)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        colecciones = (try? c.decodeIfPresent([ColeccionDocumentos].self, forKey: .colecciones)) ?? []
    }
}

public struct RespuestaCrearDocumentos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let jobId: String?
    public let coleccion: ColeccionDocumentos?
    public let progreso: ProgresoDocumentos?
    public let errores: [ErrorArchivoDocumentos]

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case estado, error, coleccion, progreso, errores
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 1
        estado = try c.decode(String.self, forKey: .estado)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        coleccion = try? c.decodeIfPresent(ColeccionDocumentos.self, forKey: .coleccion)
        progreso = try? c.decodeIfPresent(ProgresoDocumentos.self, forKey: .progreso)
        errores = (try? c.decodeIfPresent([ErrorArchivoDocumentos].self, forKey: .errores)) ?? []
    }
}

public struct RespuestaEstadoDocumentos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let coleccion: ColeccionDocumentos?
    public let trabajo: TrabajoDocumentos?
    public let progreso: ProgresoDocumentos?
    public let archivos: ConteoArchivosDocumentos?
    public let errores: [ErrorArchivoDocumentos]

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, coleccion, trabajo, progreso, archivos, errores
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 1
        estado = try c.decode(String.self, forKey: .estado)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        coleccion = try? c.decodeIfPresent(ColeccionDocumentos.self, forKey: .coleccion)
        trabajo = try? c.decodeIfPresent(TrabajoDocumentos.self, forKey: .trabajo)
        progreso = try? c.decodeIfPresent(ProgresoDocumentos.self, forKey: .progreso)
        archivos = try? c.decodeIfPresent(ConteoArchivosDocumentos.self, forKey: .archivos)
        errores = (try? c.decodeIfPresent([ErrorArchivoDocumentos].self, forKey: .errores)) ?? []
    }
}

public struct RespuestaConsultarDocumentos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let coleccion: ResumenColeccionDocumentos?
    public let resultados: [FragmentoDocumento]
    public let total: Int
    public let errores: [ErrorArchivoDocumentos]

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, coleccion, resultados, total, errores
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 1
        estado = try c.decode(String.self, forKey: .estado)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        coleccion = try? c.decodeIfPresent(ResumenColeccionDocumentos.self, forKey: .coleccion)
        resultados = (try? c.decodeIfPresent([FragmentoDocumento].self, forKey: .resultados)) ?? []
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? 0
        errores = (try? c.decodeIfPresent([ErrorArchivoDocumentos].self, forKey: .errores)) ?? []
    }
}

public struct RespuestaBorrarDocumentos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let coleccion: ResumenColeccionDocumentos?
    public let eliminado: Bool?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, coleccion, eliminado
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 1
        estado = try c.decode(String.self, forKey: .estado)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        coleccion = try? c.decodeIfPresent(ResumenColeccionDocumentos.self, forKey: .coleccion)
        eliminado = try? c.decodeIfPresent(Bool.self, forKey: .eliminado)
    }
}
