//
//  ConfiguracionPropiaHarness.swift — qué modelo usa un programa por su cuenta y cuál lleva el perfil que le preparó Brida
//
//  Solo lee, y de cada archivo solo mira el modelo y la dirección del servidor: las claves que pueda haber al lado no se
//  copian a ningún sitio. Un archivo que falta o no se entiende no dice nada.
//

import Foundation

enum ConfiguracionPropiaHarness {
    /// El id del modelo que el programa pide a un servidor de este Mac; nil si usa uno de fuera o no se sabe.
    static func modelo(de harness: String, hogar: URL) -> String? {
        let archivos = ["hermes": ".hermes/config.yaml", "codex": ".codex/config.toml", "claude-code": ".claude/settings.json"]
        return archivos[harness].flatMap { modelo(de: harness, en: hogar.appending(path: $0)) }
    }

    enum PerfilLeido: Equatable {
        case modelo(String)
        /// Falta, no se entiende o pide el modelo a un servidor de fuera.
        case otraCosa
        /// Brida no sabe leer el modelo en los archivos de ese programa.
        case sinLector
    }

    /// Lo que lleva ahora el perfil de Brida, que el propio programa puede cambiar: Hermes guarda ahí lo que se elige dentro.
    static func perfil(de harness: String, archivo: String, hogar: URL) -> PerfilLeido {
        let url = hogar.appending(path: archivo)
        guard FileManager.default.fileExists(atPath: url.path) else { return .otraCosa }
        guard ["hermes", "codex", "claude-code"].contains(harness) else { return .sinLector }
        return modelo(de: harness, en: url).map(PerfilLeido.modelo) ?? .otraCosa
    }

    private static func modelo(de harness: String, en archivo: URL) -> String? {
        do {
            let hallado: (modelo: String?, servidor: String?) = switch harness {
            case "hermes": hermes(try leer(archivo))
            case "codex": codex(try leer(archivo))
            case "claude-code": try claudeCode(leer(archivo))
            default: (nil, nil)
            }
            guard let modelo = hallado.modelo, let servidor = hallado.servidor, esDeEsteMac(servidor) else { return nil }
            return modelo
        } catch {
            return nil
        }
    }

    private static func esDeEsteMac(_ servidor: String) -> Bool {
        URL(string: servidor)?.host().map { ["127.0.0.1", "localhost", "::1"].contains($0.lowercased()) } ?? false
    }

    private static func hermes(_ texto: String) -> (String?, String?) {
        (valor("default", delBloque: "model", yaml: texto), valor("base_url", delBloque: "model", yaml: texto))
    }

    /// `model` y `model_provider` de la raíz, y la dirección que declara ese proveedor.
    private static func codex(_ texto: String) -> (String?, String?) {
        var tabla = ""
        var valores: [String: String] = [:]
        for linea in texto.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if linea.hasPrefix("[") {
                tabla = linea.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")) + "."
            } else if let igual = linea.firstIndex(of: "="), !linea.hasPrefix("#") {
                let clave = tabla + linea[..<igual].trimmingCharacters(in: .whitespaces)
                valores[clave] = sinComillas(String(linea[linea.index(after: igual)...]))
            }
        }
        return (valores["model"], valores["model_provider"].flatMap { valores["model_providers.\($0).base_url"] })
    }

    private static func claudeCode(_ texto: String) throws -> (String?, String?) {
        let raiz = try JSONSerialization.jsonObject(with: Data(texto.utf8)) as? [String: Any]
        let entorno = raiz?["env"] as? [String: Any]
        return (entorno?["ANTHROPIC_MODEL"] as? String ?? raiz?["model"] as? String, entorno?["ANTHROPIC_BASE_URL"] as? String)
    }

    /// El valor de `clave` dentro de un bloque de primer nivel de un YAML escrito con dos espacios.
    static func valor(_ clave: String, delBloque bloque: String, yaml: String) -> String? {
        yaml.components(separatedBy: .newlines)
            .drop { $0 != "\(bloque):" }.dropFirst()
            .prefix { $0.hasPrefix("  ") || $0.trimmingCharacters(in: .whitespaces).isEmpty }
            .first { $0.hasPrefix("  \(clave):") }
            .map { sinComillas(String($0.dropFirst("  \(clave):".count))) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func sinComillas(_ valor: String) -> String {
        valor.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
    }

    private static func leer(_ archivo: URL) throws -> String {
        try String(contentsOf: archivo, encoding: .utf8)
    }
}
