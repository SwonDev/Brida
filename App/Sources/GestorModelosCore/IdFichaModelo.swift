//
//  IdFichaModelo.swift — identidad de una ficha abierta en ventana
//
//  Tipo plano y cerrado: viaja como valor de `WindowGroup(for:)`, se guarda en
//  la restauración y se usa en el enrutado. Sin rutas de usuario.
//

import Foundation

public struct IdFichaModelo: Hashable, Codable, Sendable {
    public enum Origen: String, Codable, Sendable, CaseIterable {
        case inventario, hf, civitai

        public var titulo: String {
            switch self {
            case .inventario: return TextosZona02e.t("core.id-ficha-modelo.inventario")
            case .hf: return "Hugging Face"
            case .civitai: return "Civitai"
            }
        }
    }

    public let origen: Origen
    /// Clave válida para ventana, enlace y restauración.
    public let id: String
    /// Identificador original del modelo cuando no cumple el formato cerrado
    /// (por ejemplo un repo `org/nombre`). Solo se usa para resolver la ficha.
    public let referencia: String?
    public let titulo: String?

    public init(origen: Origen, id: String, referencia: String? = nil, titulo: String? = nil) {
        self.origen = origen
        self.id = id
        self.referencia = referencia
        self.titulo = titulo
    }

    /// Deriva una clave segura desde el identificador publicado por el backend.
    public static func clave(_ valor: String) -> String {
        var resultado = ""
        var guion = false
        for caracter in valor.lowercased() {
            if caracter.isASCII, caracter.isLetter || caracter.isNumber || caracter == "." {
                resultado.append(caracter)
                guion = false
            } else if !guion, !resultado.isEmpty {
                resultado.append("-")
                guion = true
            }
        }
        while resultado.hasSuffix("-") || resultado.hasSuffix(".") { resultado.removeLast() }
        return String(resultado.prefix(128))
    }

    /// Clave de ventana: una ficha por modelo y origen, sin duplicados.
    public var claveVentana: String { "\(origen.rawValue)://\(id)" }

    /// La identidad es solo la clave de ventana: el título y la referencia
    /// son datos de presentación, no distinguen dos ventanas.
    public static func == (lado: IdFichaModelo, otro: IdFichaModelo) -> Bool {
        lado.claveVentana == otro.claveVentana
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(claveVentana)
    }

    /// Mismo formato cerrado que los enlaces: minúsculas, dígitos, puntos y
    /// guiones, sin puntuación al inicio o al final (máx. 128 caracteres).
    public var valido: Bool {
        guard (1...128).contains(id.count),
              let primero = id.first, let ultimo = id.last else { return false }
        func permitido(_ caracter: Character) -> Bool {
            caracter.isASCII && (caracter.isLetter || caracter.isNumber)
                && caracter.lowercased() == String(caracter)
        }
        guard permitido(primero), permitido(ultimo) else { return false }
        var puntoPrevio = false
        for caracter in id {
            if caracter == "." {
                if puntoPrevio { return false }
                puntoPrevio = true
            } else if caracter == "-" || permitido(caracter) {
                puntoPrevio = false
            } else {
                return false
            }
        }
        return true
    }
}
