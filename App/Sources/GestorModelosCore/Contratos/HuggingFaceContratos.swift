//
//  HuggingFaceContratos.swift — campos de Hugging Face en los ítems de `explorar`
//
//  Todo es opcional: una clave ausente (`explorar` anterior), un `null`
//  (Civitai) o un valor con otra forma nunca invalidan la página. Se reutilizan
//  los envoltorios tolerantes de Civitai.swift.
//

import Foundation

/// Estimación publicada para una cuantización concreta por `explorar`.
public struct CuantizacionCabeHF: Codable, Sendable, Equatable, Identifiable {
    public let cuantizacion: String
    public let bytes: Int?
    public let archivos: [String]
    public let cabe: Bool?
    public let motivo: String?

    public var id: String { cuantizacion }

    private enum CodingKeys: String, CodingKey { case cuantizacion, bytes, archivos, cabe, motivo }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cuantizacion = c.tolerante(String.self, .cuantizacion) ?? ""
        bytes = c.tolerante(Int.self, .bytes)
        archivos = c.listaTolerante(String.self, .archivos) ?? []
        cabe = c.tolerante(Bool.self, .cabe)
        motivo = c.tolerante(String.self, .motivo)
    }
}

/// Último commit que el backend pudo asociar a una entrada del árbol HF.
public struct CommitArbolHF: Codable, Sendable, Equatable {
    public let id: String?
    public let titulo: String?
    public let fecha: String?
}

/// Entrada del árbol publicado en la ficha HF (`/tree/<sha>?recursive=true`).
public struct EntradaArbolHF: Codable, Sendable, Equatable, Identifiable {
    public let ruta: String
    public let tipo: String?
    public let bytes: Int?
    public let ultimoCommit: CommitArbolHF?

    public var id: String { ruta }

    /// Carpeta que contiene la entrada; `""` si está en la raíz.
    public var carpeta: String {
        guard let indice = ruta.lastIndex(of: "/") else { return "" }
        return String(ruta[ruta.startIndex..<indice])
    }

    /// Nombre del fichero o carpeta, sin la ruta previa.
    public var nombre: String {
        guard let indice = ruta.lastIndex(of: "/") else { return ruta }
        return String(ruta[ruta.index(after: indice)...])
    }

    public enum CodingKeys: String, CodingKey {
        case ruta, tipo, bytes
        case ultimoCommit = "ultimo_commit"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ruta = c.tolerante(String.self, .ruta) ?? ""
        tipo = c.tolerante(String.self, .tipo)
        bytes = c.tolerante(Int.self, .bytes)
        ultimoCommit = c.tolerante(CommitArbolHF.self, .ultimoCommit)
    }
}

/// Modelo derivado de la ficha HF. `relacion` es cerrada en el productor.
public struct DerivadoHF: Codable, Sendable, Equatable, Identifiable {
    public let repo: String
    public let relacion: String?

    public var id: String { repo }

    public enum CodingKeys: String, CodingKey { case repo, relacion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repo = c.tolerante(String.self, .repo) ?? ""
        relacion = c.tolerante(String.self, .relacion)
    }
}

/// Archivo instalado localmente que el backend asocia al repo en la ficha HF.
public struct ArchivoLocalHF: Codable, Sendable, Equatable, Identifiable {
    public let nombre: String
    public let revision: String?
    public let bytes: Int?
    public let rol: String?
    public let modalidad: String?
    public let fuente: String?

    public var id: String { nombre }

    public enum CodingKeys: String, CodingKey { case nombre, revision, bytes, rol, modalidad, fuente }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nombre = c.tolerante(String.self, .nombre) ?? ""
        revision = c.tolerante(String.self, .revision)
        bytes = c.tolerante(Int.self, .bytes)
        rol = c.tolerante(String.self, .rol)
        modalidad = c.tolerante(String.self, .modalidad)
        fuente = c.tolerante(String.self, .fuente)
    }
}

/// Bloque `local` de la ficha HF: lo que hay instalado de verdad y si es utilizable.
public struct LocalHF: Codable, Sendable, Equatable {
    public let rol: String?
    public let modalidad: String?
    public let utilizable: Bool?
    public let motivo: String?
    public let archivos: [ArchivoLocalHF]

    public enum CodingKeys: String, CodingKey { case rol, modalidad, utilizable, motivo, archivos }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rol = c.tolerante(String.self, .rol)
        modalidad = c.tolerante(String.self, .modalidad)
        utilizable = c.tolerante(Bool.self, .utilizable)
        motivo = c.tolerante(String.self, .motivo)
        archivos = c.listaTolerante(ArchivoLocalHF.self, .archivos) ?? []
    }
}

extension ItemCatalogo {
    /// Árbol de la ficha HF; vacío en Civitai y en listados.
    public var arbolPublicado: [EntradaArbolHF] { arbolHF ?? [] }
    /// Derivados de la ficha HF; vacío en Civitai y en listados.
    public var derivadosPublicados: [DerivadoHF] { derivadosHF ?? [] }
    /// Bloque de instalación local de la ficha HF; `nil` si no consta.
    public var instalacionLocal: LocalHF? { localHF }
}
