//
//  TextoHablado.swift — lo que se dice en voz alta de una respuesta escrita
//
//  El Asistente escribe con formato: código, enlaces, listas, tablas. Leído tal cual no se entiende. Aquí queda solo lo que
//  diría una persona, y se entrega según se escribe: cada trozo es definitivo, porque lo ya dicho no se puede retirar.
//

import Foundation

public nonisolated struct TextoHablado: Sendable {
    /// Lo que ya se ha mandado decir.
    public private(set) var dicho = ""

    private static let cierran = ".:;,!?…。！？"

    public init() {}

    /// Lo nuevo que se puede decir de `escrito`, que siempre es la respuesta entera hasta ahora. Con `final`, lo que quede.
    public mutating func nuevo(_ escrito: String, final: Bool = false) -> String {
        let limpio = Self.limpio(final ? escrito : Self.estable(escrito))
        guard limpio.count > dicho.count, limpio.hasPrefix(dicho) else { return "" }
        let trozo = String(limpio.dropFirst(dicho.count))
        dicho = limpio
        return trozo
    }

    /// Lo que quede de `escrito` cuando se para a hacer otra cosa y seguirá en otro párrafo. Acaba en punto, como hará `limpio`, y
    /// con el espacio que cierra la última palabra: si no, la voz la guarda hasta saber que está entera.
    public mutating func pausa(_ escrito: String) -> String {
        var trozo = nuevo(escrito + "\n")
        if let ultima = dicho.last, !Self.cierran.contains(ultima) { (trozo, dicho) = (trozo + ".", dicho + ".") }
        return trozo + " "
    }

    /// `texto` empieza por lo que ya se ha dicho.
    public func sigue(_ texto: String) -> Bool { Self.limpio(texto).hasPrefix(dicho) }

    /// Lo que falta de la respuesta definitiva. Si no es la que se estaba diciendo, porque algo ha fallado, se dice entera.
    public mutating func cierre(_ definitiva: String) -> String {
        guard !sigue(definitiva) else { return nuevo(definitiva, final: true) }
        dicho = ""
        return " " + nuevo(definitiva, final: true)
    }

    /// Hasta dónde ya no puede cambiar el sentido: el último espacio fuera de un bloque, un enlace o una marca sin cerrar.
    static func estable(_ texto: String) -> String {
        var hasta = texto.startIndex
        var enBloque = false, enCodigo = false, corchetes = 0, parentesis = false
        var linea = texto.startIndex
        while linea < texto.endIndex {
            let fin = texto[linea...].firstIndex(of: "\n") ?? texto.endIndex
            let contenido = texto[linea..<fin]
            let completa = fin < texto.endIndex
            if contenido.drop(while: \.isWhitespace).hasPrefix("```") {
                guard completa else { return String(texto[..<hasta]) }
                enBloque.toggle()
            } else if !enBloque {
                // Una fila de tabla o un principio de línea que aún puede ser marca esperan a estar enteros.
                let tabla = contenido.drop(while: \.isWhitespace).hasPrefix("|")
                enCodigo = false; corchetes = 0; parentesis = false
                var anterior: Character = " "
                var i = contenido.startIndex
                while i < contenido.endIndex {
                    let letra = contenido[i]
                    switch letra {
                    case "`": enCodigo.toggle()
                    case "[" where !enCodigo: corchetes += 1
                    case "]" where !enCodigo: corchetes = max(0, corchetes - 1)
                    case "(" where anterior == "]": parentesis = true
                    case ")" where parentesis: parentesis = false
                    default: break
                    }
                    let siguiente = contenido.index(after: i)
                    if letra.isWhitespace, !enCodigo, corchetes == 0, !parentesis, !tabla { hasta = siguiente }
                    anterior = letra
                    i = siguiente
                }
            }
            guard completa else { break }
            linea = texto.index(after: fin)
            if !enBloque { hasta = linea }
        }
        return String(texto[..<hasta])
    }

    /// Sin código, tablas, direcciones ni marcas; cada renglón acaba como una frase para que la voz respire. Lo limpio de un
    /// texto que crece empieza siempre por lo limpio de antes.
    static func limpio(_ texto: String) -> String {
        var renglones: [String] = []
        var enBloque = false
        for cruda in texto.split(separator: "\n", omittingEmptySubsequences: false) {
            let linea = cruda.trimmingCharacters(in: .whitespaces)
            if linea.hasPrefix("```") { enBloque.toggle(); continue }
            guard !enBloque, !linea.hasPrefix("|") else { continue }
            let frase = sinMarcas(linea.replacing(/^(?:#{1,6}|>|[-*+•]|\d{1,3}[.)])(?:\s+|$)/, with: "")
                .replacing(/!\[[^\]]*\]\([^)]*\)/, with: "")
                .replacing(/\[([^\]]+)\]\([^)]*\)/) { String($0.output.1) }
                .replacing(/https?:\/\/(?:www\.)?([^\s\/)]+)[^\s)]*/) { String($0.output.1) })
            if frase.contains(where: { $0.isLetter || $0.isNumber }) { renglones.append(frase) }
        }
        return renglones.enumerated().map { indice, frase in
            guard indice < renglones.count - 1 else { return frase }
            return frase + (frase.last.map(cierran.contains) == true ? " " : ". ")
        }.joined()
    }

    /// Quita asteriscos, acentos graves, tildes de tachado y emojis, y los guiones bajos que no separan palabras.
    private static func sinMarcas(_ linea: String) -> String {
        let letras = Array(linea)
        var salida = ""
        for (i, letra) in letras.enumerated() {
            let pegadaAntes = i > 0 && !letras[i - 1].isWhitespace
            let pegadaDespues = i + 1 < letras.count && !letras[i + 1].isWhitespace
            switch letra {
            case "`": continue
            case "*", "~":
                if pegadaAntes || pegadaDespues || i + 1 == letras.count { continue }
                salida.append(letra)
            case "_": salida += pegadaAntes && pegadaDespues ? " " : ""
            default:
                if letra.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) { continue }
                salida.append(letra)
            }
        }
        return salida.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
