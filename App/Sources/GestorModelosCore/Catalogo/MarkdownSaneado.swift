//
//  MarkdownSaneado.swift — model card como texto, nunca como HTML
//
//  El model card es contenido no confiable: se recorta a 512 KiB y a las líneas y celdas que se pueden pintar, se le quita
//  el front matter, las etiquetas HTML, las imágenes y las URL, y se devuelve como líneas con nivel para que SwiftUI
//  aplique estilo sin renderizar HTML ni crear enlaces activos.
//
//  Los enlaces conservan su TEXTO. Lo que deja el borrado (espacios dobles, «Guide .», «, and .», «()») se limpia para que
//  la frase se lea entera. Las tablas se devuelven fila a fila con su cabecera, para pintarlas como pares legibles; nunca
//  con barras en crudo. El código se omite.
//

import Foundation

public struct LineaCard: Sendable, Equatable, Identifiable {
    public let id: Int
    public let texto: String
    /// 1–3 encabezado, 0 párrafo, -1 viñeta, -2 fila de tabla (`celdas` y `cabecera`).
    public let nivel: Int
    /// Solo filas de tabla: celdas saneadas, en orden de columna.
    public let celdas: [String]
    /// Solo filas de tabla: cabecera de la tabla a la que pertenece la fila.
    public let cabecera: [String]

    public init(id: Int, texto: String, nivel: Int, celdas: [String] = [], cabecera: [String] = []) {
        self.id = id
        self.texto = texto
        self.nivel = nivel
        self.celdas = celdas
        self.cabecera = cabecera
    }

    public static let nivelFilaTabla = -2
    public var esFilaTabla: Bool { nivel == Self.nivelFilaTabla }
}

public enum MarkdownSaneado {
    private static let topeBytes = 512 * 1024
    /// La vista pinta todas las líneas: con cientos de miles se quedaría parada. Una ficha larga de verdad no llega a mil.
    static let maximoLineas = 3_000
    /// Las que no dejan nada que pintar, como las vacías, también cuesta leerlas.
    static let maximoLeidas = 20_000
    static let maximoCeldas = 40
    /// La cabecera se repite en cada fila de su tabla.
    static let maximoCabecera = 200

    public static func lineas(_ markdown: String?) -> [LineaCard] {
        guard let markdown, !markdown.isEmpty else { return [] }
        let recortado = String(decoding: markdown.utf8.prefix(topeBytes), as: UTF8.self)
        var resultado: [LineaCard] = []
        var enFrontMatter = false
        var enCodigo = false
        var cabeceraTabla: [String] = []
        var esperandoSeparador = false

        func anadir(_ texto: String, nivel: Int, celdas: [String] = [], cabecera: [String] = []) {
            resultado.append(LineaCard(id: resultado.count, texto: texto, nivel: nivel,
                                       celdas: celdas, cabecera: cabecera))
        }

        // `isNewline` y no «\n»: un salto de Windows es un solo carácter y dejaría la ficha entera en una línea.
        for (indice, crudo) in recortado.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            guard resultado.count < maximoLineas, indice < maximoLeidas else { break }
            let original = String(crudo).trimmingCharacters(in: .whitespaces)
            if indice == 0, original == "---" { enFrontMatter = true; continue }
            if enFrontMatter {
                if original == "---" { enFrontMatter = false }
                continue
            }
            // La estructura se detecta ya sin escapes: el backend envía «\#», «\|» o «\`\`\`».
            var linea = quitar(original, con: escape, reemplazo: "$1")
            if linea.hasPrefix("```") || linea.hasPrefix("~~~") { enCodigo.toggle(); continue }
            if enCodigo { continue }

            // Tablas: la primera fila es la cabecera si la sigue un separador.
            if esFilaDeTabla(linea) {
                let celdas = celdasDeTabla(linea)
                if esSeparadorDeTabla(celdas) {
                    esperandoSeparador = false
                    continue
                }
                let limpias = celdas.map { limpiarEnLinea($0) }
                if cabeceraTabla.isEmpty {
                    cabeceraTabla = limpias.map { String($0.prefix(maximoCabecera)) }
                    esperandoSeparador = true
                    continue
                }
                esperandoSeparador = false
                guard limpias.contains(where: { !$0.isEmpty }) else { continue }
                anadir(resumenFila(limpias, cabecera: cabeceraTabla), nivel: LineaCard.nivelFilaTabla,
                       celdas: limpias, cabecera: cabeceraTabla)
                continue
            }
            if esperandoSeparador {
                // Una sola línea con barras sin separador: se lee como párrafo.
                let texto = cabeceraTabla.filter { !$0.isEmpty }.joined(separator: " · ")
                if !texto.isEmpty { anadir(texto, nivel: 0) }
                esperandoSeparador = false
            }
            cabeceraTabla = []

            if Set(linea).count == 1, ["-", "*", "_", "="].contains(linea.first ?? " "), linea.count >= 3 {
                continue // regla horizontal o subrayado de título, no contenido
            }

            let almohadillas = linea.prefix(while: { $0 == "#" }).count
            if (1...6).contains(almohadillas), linea.count > almohadillas,
               linea[linea.index(linea.startIndex, offsetBy: almohadillas)] == " " {
                let texto = limpiarEnLinea(String(linea.dropFirst(almohadillas + 1)))
                if !texto.isEmpty { anadir(texto, nivel: min(almohadillas, 3)) }
                continue
            }
            var nivel = 0
            if linea.hasPrefix("- ") || linea.hasPrefix("* ") || linea.hasPrefix("+ ") {
                linea = String(linea.dropFirst(2))
                nivel = -1
            } else if linea.hasPrefix("> ") {
                linea = String(linea.dropFirst(2))
            }
            // Código que llegó sin su valla (README truncado por el origen):
            // no es prosa y no se pinta como tal.
            if nivel == 0, pareceCodigo(linea) { continue }
            let texto = limpiarEnLinea(linea)
            if !texto.isEmpty { anadir(texto, nivel: nivel) }
        }
        if esperandoSeparador {
            let texto = cabeceraTabla.filter { !$0.isEmpty }.joined(separator: " · ")
            if !texto.isEmpty { anadir(texto, nivel: 0) }
        }
        return resultado
    }

    // MARK: - Limpieza en línea

    /// Texto plano legible: sin HTML, imágenes, URL, énfasis ni restos del borrado.
    public static func limpiarEnLinea(_ entrada: String) -> String {
        var texto = quitar(entrada, con: escape, reemplazo: "$1")
        texto = quitar(texto, con: imagen, reemplazo: "")
        texto = quitar(texto, con: etiqueta, reemplazo: " ")
        texto = quitar(texto, con: enlace, reemplazo: "$1")
        texto = quitar(texto, con: udp, reemplazo: "[enlace]")
        texto = texto.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        for (patron, plantilla) in enfasis { texto = quitar(texto, con: patron, reemplazo: plantilla) }
        for (patron, plantilla) in restos { texto = quitar(texto, con: patron, reemplazo: plantilla) }
        texto = quitarParentesisHuerfanos(texto)
        texto = texto.trimmingCharacters(in: .whitespaces)
        // Una línea que solo era puntuación no es contenido.
        if texto.unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.union(.symbols).union(.whitespaces).contains($0) }) {
            return ""
        }
        return texto
    }

    /// «Qwen3 (14B) · Performance: 3x faster · Memory use: 70% less».
    static func resumenFila(_ celdas: [String], cabecera: [String]) -> String {
        var partes: [String] = []
        for (indice, celda) in celdas.enumerated() where !celda.isEmpty {
            let titulo = indice < cabecera.count ? cabecera[indice] : ""
            partes.append(indice == 0 || titulo.isEmpty ? celda : "\(titulo): \(celda)")
        }
        return partes.joined(separator: " · ")
    }

    /// Sentencia de código suelta: asignación al inicio o palabra clave de
    /// Python o de shell. Se aplica solo a párrafos, nunca a títulos ni viñetas.
    public static func pareceCodigo(_ linea: String) -> Bool {
        let rango = NSRange(linea.startIndex..<linea.endIndex, in: linea)
        return codigo.contains { $0?.firstMatch(in: linea, range: rango) != nil }
    }

    private static let codigo: [NSRegularExpression?] = [
        compilar(#"^[A-Za-z_][\w.]*(\[[^\]]*\])?\s*(=|\+=|-=)\s*[^=\s]"#),
        compilar(#"^(print|import|def|class|return|raise|elif|except|try|else|finally)\b.*[:)]?$"#),
        compilar(#"^from\s+\S+\s+import\s"#),
        compilar(#"^(pip|python3?|vllm|sglang|ollama|llama-cli|llama-server|curl|git)\s+\S"#),
    ]

    private static func esFilaDeTabla(_ linea: String) -> Bool {
        linea.hasPrefix("|") && linea.dropFirst().contains("|")
    }

    private static func celdasDeTabla(_ linea: String) -> [String] {
        var cuerpo = Substring(linea)
        if cuerpo.hasPrefix("|") { cuerpo = cuerpo.dropFirst() }
        if cuerpo.hasSuffix("|") { cuerpo = cuerpo.dropLast() }
        return cuerpo.split(separator: "|", omittingEmptySubsequences: false)
            .prefix(maximoCeldas)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func esSeparadorDeTabla(_ celdas: [String]) -> Bool {
        !celdas.isEmpty && celdas.allSatisfy { celda in
            !celda.isEmpty && celda.allSatisfy { "-:".contains($0) } && celda.contains("-")
        }
    }

    /// Un «)» sin su «(» (resto de una URL cortada) se elimina; los pares se conservan.
    private static func quitarParentesisHuerfanos(_ texto: String) -> String {
        var abiertos = 0
        var salida = ""
        for caracter in texto {
            if caracter == "(" { abiertos += 1 }
            if caracter == ")" {
                if abiertos == 0 { continue }
                abiertos -= 1
            }
            salida.append(caracter)
        }
        return salida
    }

    private static func quitar(
        _ texto: String, con expresion: NSRegularExpression?, reemplazo: String
    ) -> String {
        guard let expresion else { return texto }
        let rango = NSRange(texto.startIndex..<texto.endIndex, in: texto)
        return expresion.stringByReplacingMatches(in: texto, range: rango, withTemplate: reemplazo)
    }

    private static func compilar(_ patron: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: patron)
    }

    // El texto lo escribe otro y se lee en el hilo de la interfaz: ningún patrón pasa por encima de otra marca como la que
    // busca. Si lo hiciera, miles de «<», «[» o «**» sin cerrar costarían el cuadrado de su número.
    private static let etiqueta = compilar("<[^<>]+>")
    private static let escape = compilar(#"\\([\\`*_{}\[\]()#+\-.!|>~])"#)
    private static let imagen = compilar(#"!\[[^\[\]]*\]\([^)\[]*\)"#)
    private static let enlace = compilar(#"\[([^\[\]]+)\]\([^)\[]*\)"#)
    private static let udp = compilar(#"https?://[^\s)]+"#)

    /// Negrita, cursiva, tachado y código en línea pierden sus marcas, no su texto.
    private static let enfasis: [(NSRegularExpression?, String)] = [
        (compilar(#"\*\*(?=\S)([^*]++(?:\*[^*]++)*+)(?<=\S)\*\*"#), "$1"),
        (compilar(#"__(?=\S)([^_]++(?:_[^_]++)*+)(?<=\S)__"#), "$1"),
        (compilar(#"~~(?=\S)([^~]++(?:~[^~]++)*+)(?<=\S)~~"#), "$1"),
        (compilar(#"(?<![\w*])\*(?=\S)([^*]+?)(?<=\S)\*(?![\w*])"#), "$1"),
        (compilar(#"(?<![\w])_(?=\S)([^_]+?)(?<=\S)_(?![\w])"#), "$1"),
        (compilar(#"`([^`]+)`"#), "$1"),
    ]

    /// Restos del borrado de enlaces y etiquetas: espacios dobles, espacio antes
    /// de la puntuación, enumeraciones vacías («, and .») y paréntesis vacíos.
    private static let restos: [(NSRegularExpression?, String)] = [
        (compilar(#"\s{2,}"#), " "),
        // Cola de una URL cortada por el borrado: «-Conversational.ipynb)».
        (compilar(#"(?<!\S)[-_/][\w.-]*\.(?:ipynb|py|html?)\)?(?!\w)"#), " "),
        (compilar(#"\(\s*\)"#), " "),
        (compilar(#"[ \t]{2,}"#), " "),
        (compilar(#"\(\s+"#), "("),
        (compilar(#"\s+([.,;:!?)\]…])"#), "$1"),
        (compilar(#",(\s*,)+"#), ","),
        (compilar(#",\s*(?:and|or|y|o|e|u)\s*([.;:!?])"#), "$1"),
        (compilar(#",\s*([.;:!?])"#), "$1"),
        (compilar(#"^[\s,.;:!?)]+"#), ""),
        (compilar(#"[ \t]{2,}"#), " "),
    ]
}
