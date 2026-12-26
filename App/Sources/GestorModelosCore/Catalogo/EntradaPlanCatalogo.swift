//
//  EntradaPlanCatalogo.swift — entrada de `planificar`, solo plan
//

import Foundation

/// Entrada de `planificar`: solo `origen`, `repo`/`modelo`,
/// `revision`/`version` y, si existe, el archivo elegido. El backend vuelve a
/// resolver y validar todo.
public enum EntradaPlanCatalogo: Sendable, Hashable {
    case hf(repo: String, revision: String?, archivo: String?)
    case civitai(modelo: String, version: String?, archivo: String?)

    /// Cómo se reconoce en un botón. Muchos modelos llaman igual a su archivo: el modelo va siempre.
    public var nombre: String {
        let partes = switch self {
        case let .hf(repo, _, archivo): [repo, archivo]
        case let .civitai(modelo, version, archivo): ["Civitai \(modelo)", version, archivo]
        }
        return partes.compactMap(\.self).joined(separator: " · ")
    }

    public var json: String {
        var objeto: [String: String] = [:]
        switch self {
        case let .hf(repo, revision, archivo):
            objeto["origen"] = "hf"
            objeto["repo"] = repo
            if let revision { objeto["revision"] = revision }
            if let archivo { objeto["archivo"] = archivo }
        case let .civitai(modelo, version, archivo):
            objeto["origen"] = "civitai"
            objeto["modelo"] = modelo
            if let version { objeto["version"] = version }
            // id del archivo publicado por `explorar`; el backend vuelve a
            // validarlo.
            if let archivo { objeto["archivo"] = archivo }
        }
        let datos = try? JSONSerialization.data(withJSONObject: objeto, options: [.sortedKeys])
        return String(decoding: datos ?? Data(), as: UTF8.self)
    }
}
