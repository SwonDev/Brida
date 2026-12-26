//
//  MarkdownChatVLM.swift — Markdown de las respuestas del modelo, en bloques
//
//  Analizador propio por líneas, sin HTML. Admite lo que escriben los modelos aunque no sea del todo correcto: listas
//  anidadas con dos espacios, numeraciones que siguen tras una línea en blanco, código con sangría y sin cercar.
//  Mientras llega el texto no se enseña nada a medio escribir: ni las barras de una tabla que aún no tiene su línea de
//  guiones, ni los asteriscos de una negrita sin cerrar.
//

import Foundation

nonisolated indirect enum BloqueMarkdownChatVLM: Equatable, Sendable {
    case parrafo(String)
    case encabezado(nivel: Int, texto: String)
    case lista(ListaMarkdownChatVLM)
    case tabla(encabezados: [String], alineaciones: [AlineacionTablaMarkdownChatVLM], filas: [[String]])
    case cita([BloqueMarkdownChatVLM])
    case codigo(lenguaje: String?, contenido: String)
    /// Una fórmula en su propia línea, sin sus marcas.
    case formula(String)
    case regla
}

nonisolated struct ListaMarkdownChatVLM: Equatable, Sendable {
    struct Elemento: Equatable, Sendable {
        /// `nil` si no lleva casilla.
        var marcada: Bool?
        var bloques: [BloqueMarkdownChatVLM]
    }

    /// El número del primero; `nil` si van con puntos.
    var inicio: Int?
    var elementos: [Elemento]

    init(inicio: Int? = nil, elementos: [Elemento]) {
        self.inicio = inicio
        self.elementos = elementos
    }

    /// Una lista de frases sueltas.
    init(inicio: Int? = nil, _ textos: [String]) {
        self.init(inicio: inicio, elementos: textos.map { Elemento(marcada: nil, bloques: [.parrafo($0)]) })
    }
}

nonisolated enum AlineacionTablaMarkdownChatVLM: Equatable, Sendable {
    case izquierda, centro, derecha
}

nonisolated enum AnalizadorMarkdownChatVLM {
    /// Más niveles que estos no son un texto: se quedan como párrafos.
    private static let topeNiveles = 8

    /// `enCurso`: el texto aún está llegando y su final puede estar a medias.
    static func bloques(_ texto: String, enCurso: Bool = false) -> [BloqueMarkdownChatVLM] {
        // `isNewline` y no «\n»: un salto de Windows es un solo carácter.
        var lineas = texto.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if enCurso { retener(&lineas) }
        let hechos = analizar(lineas, nivel: 0)
        return enCurso ? cerrado(hechos) : hechos
    }

    /// Lo último que se está escribiendo puede ser una frase suelta o la de dentro de una lista o de una cita.
    private static func cerrado(_ bloques: [BloqueMarkdownChatVLM]) -> [BloqueMarkdownChatVLM] {
        guard let ultimo = bloques.last else { return bloques }
        let hecho: BloqueMarkdownChatVLM
        switch ultimo {
        case .parrafo(let texto): hecho = .parrafo(TextoEnCurso.cerrado(texto))
        case .encabezado(let nivel, let texto): hecho = .encabezado(nivel: nivel, texto: TextoEnCurso.cerrado(texto))
        case .cita(let dentro): hecho = .cita(cerrado(dentro))
        case .lista(var lista):
            if let fin = lista.elementos.indices.last { lista.elementos[fin].bloques = cerrado(lista.elementos[fin].bloques) }
            hecho = .lista(lista)
        case .tabla, .codigo, .formula, .regla: return bloques
        }
        return bloques.dropLast() + [hecho]
    }

    // MARK: - Lo que está a medias

    /// Quita del final lo que todavía no se sabe qué va a ser.
    private static func retener(_ lineas: inout [Substring]) {
        // El salto con el que acaba lo que ha llegado no es todavía una línea en blanco.
        if lineas.count > 1, lineas.last?.isEmpty == true { lineas.removeLast() }
        guard let ultima = lineas.last, !dentroDeCerca(lineas.dropLast()) else { return }
        let limpia = ultima.trimmingCharacters(in: .whitespaces)
        let marcas: Set<String> = ["-", "*", "+", "`", "``", "#", "##", "###", "####", "$", "\\", "~", "~~", "**", ">"]
        if marcas.contains(limpia) || (limpia.count <= 4 && limpia.last.map { ".)".contains($0) } == true && limpia.dropLast().allSatisfy(\.isNumber)) {
            lineas.removeLast()
            return
        }
        // «- [» puede acabar siendo una casilla.
        if let marca = Marca(ultima), marca.texto.count <= 3, marca.texto.first == "[" {
            lineas.removeLast()
            return
        }
        // Una fila de tabla se enseña cuando ya se sabe que es una tabla, y cuando está entera.
        guard limpia.hasPrefix("|") else { return }
        let anteriores = lineas.dropLast().reversed().prefix { $0.trimmingCharacters(in: .whitespaces).hasPrefix("|") }
        if anteriores.isEmpty {
            lineas.removeLast()
        } else if anteriores.count == 1, separadorTabla(limpia)?.count != celdasTabla(String(anteriores.first ?? ""))?.count {
            lineas.removeLast(2)
        } else if anteriores.count > 1, !limpia.hasSuffix("|") || (celdasTabla(limpia)?.count ?? 0) < (celdasTabla(String(anteriores.last ?? ""))?.count ?? 0) {
            lineas.removeLast()
        }
    }

    private static func dentroDeCerca(_ lineas: ArraySlice<Substring>) -> Bool {
        var abierta: Cerca?
        for linea in lineas {
            if let actual = abierta {
                if actual.cierra(linea) { abierta = nil }
            } else {
                abierta = Cerca(linea)
            }
        }
        return abierta != nil
    }

    // MARK: - Bloques

    private struct Cerca {
        let marca: Character
        let veces: Int
        let sangria: Int
        let lenguaje: String?

        init?(_ linea: Substring) {
            sangria = linea.prefix { $0 == " " }.count
            let resto = linea.dropFirst(sangria)
            guard let primera = resto.first, primera == "`" || primera == "~" else { return nil }
            marca = primera
            veces = resto.prefix { $0 == primera }.count
            guard veces >= 3 else { return nil }
            let detras = resto.dropFirst(veces).trimmingCharacters(in: .whitespaces)
            // ```` ```x``` ```` en una línea es código dentro de un párrafo.
            guard !detras.contains("`") else { return nil }
            let palabra = detras.split(whereSeparator: { $0.isWhitespace || $0 == "{" || $0 == ":" }).first.map(String.init)
            lenguaje = palabra
        }

        func cierra(_ linea: Substring) -> Bool {
            let limpia = linea.trimmingCharacters(in: .whitespaces)
            return limpia.count >= veces && limpia.allSatisfy { $0 == marca }
        }
    }

    private struct Marca {
        let sangria: Int
        /// Dónde empieza el texto.
        let contenido: Int
        let numero: Int?
        let texto: Substring

        init?(_ linea: Substring) {
            sangria = AnalizadorMarkdownChatVLM.sangria(linea)
            let resto = linea.drop { $0 == " " || $0 == "\t" }
            let ancho: Int
            if let primera = resto.first, "-*+•".contains(primera) {
                (numero, ancho) = (nil, 1)
            } else {
                let cifras = resto.prefix { $0.isASCII && $0.isNumber }
                guard (1...6).contains(cifras.count), let cierre = resto.dropFirst(cifras.count).first, cierre == "." || cierre == ")" else { return nil }
                (numero, ancho) = (Int(cifras), cifras.count + 1)
            }
            let detras = resto.dropFirst(ancho)
            guard detras.isEmpty || detras.first == " " || detras.first == "\t" else { return nil }
            let huecos = detras.prefix { $0 == " " }.count
            // Con más de cuatro, lo de dentro es código con sangría.
            let hueco = huecos > 4 ? 1 : max(1, huecos)
            contenido = sangria + ancho + hueco
            texto = detras.dropFirst(hueco)
        }
    }

    private static func analizar(_ lineas: [Substring], nivel: Int) -> [BloqueMarkdownChatVLM] {
        var bloques: [BloqueMarkdownChatVLM] = []
        var parrafo: [String] = []
        var i = 0

        func vaciar() {
            if !parrafo.isEmpty { bloques.append(.parrafo(parrafo.joined(separator: "\n"))) }
            parrafo = []
        }

        while i < lineas.count {
            let linea = lineas[i]
            let limpia = linea.trimmingCharacters(in: .whitespaces)
            if limpia.isEmpty {
                vaciar()
                i += 1
                continue
            }
            if parrafo.isEmpty, sangria(linea) >= 4, Marca(linea) == nil || nivel == 0 {
                bloques.append(.codigo(lenguaje: nil, contenido: codigoSangrado(lineas, &i)))
                continue
            }
            if let cerca = Cerca(linea) {
                vaciar()
                i += 1
                var dentro: [String] = []
                while i < lineas.count, !cerca.cierra(lineas[i]) {
                    dentro.append(String(quitarSangria(lineas[i], hasta: cerca.sangria)))
                    i += 1
                }
                i += 1
                bloques.append(.codigo(lenguaje: cerca.lenguaje, contenido: dentro.joined(separator: "\n")))
                continue
            }
            if let formula = formula(lineas, &i, limpia) {
                vaciar()
                bloques.append(.formula(formula))
                continue
            }
            if let encabezado = encabezado(limpia) {
                vaciar()
                bloques.append(encabezado)
                i += 1
                continue
            }
            if esRegla(limpia) {
                vaciar()
                bloques.append(.regla)
                i += 1
                continue
            }
            if let encabezados = celdasTabla(limpia), i + 1 < lineas.count,
               let alineaciones = separadorTabla(String(lineas[i + 1])), alineaciones.count == encabezados.count {
                vaciar()
                i += 2
                var filas: [[String]] = []
                while i < lineas.count, let celdas = celdasTabla(String(lineas[i])) {
                    filas.append(Array((celdas + Array(repeating: "", count: encabezados.count)).prefix(encabezados.count)))
                    i += 1
                }
                bloques.append(.tabla(encabezados: encabezados, alineaciones: alineaciones, filas: filas))
                continue
            }
            if limpia.hasPrefix(">"), nivel < topeNiveles {
                vaciar()
                var dentro: [Substring] = []
                // La misma medida de los huecos que arriba: con otra, un tabulador antes de «>» no avanzaría nunca.
                while i < lineas.count, case let resto = lineas[i].trimmingCharacters(in: .whitespaces), resto.hasPrefix(">") {
                    let texto = Substring(resto).dropFirst()
                    dentro.append(texto.first == " " ? texto.dropFirst() : texto)
                    i += 1
                }
                bloques.append(.cita(analizar(dentro, nivel: nivel + 1)))
                continue
            }
            // En mitad de un párrafo, «2024. Fue un año» no empieza una lista.
            if let marca = Marca(linea), nivel < topeNiveles, parrafo.isEmpty || marca.numero == nil || marca.numero == 1 {
                vaciar()
                bloques.append(.lista(lista(lineas, &i, desde: marca, nivel: nivel)))
                continue
            }
            parrafo.append(limpia)
            i += 1
        }
        vaciar()
        return bloques
    }

    private static func lista(_ lineas: [Substring], _ i: inout Int, desde primera: Marca, nivel: Int) -> ListaMarkdownChatVLM {
        var lista = ListaMarkdownChatVLM(inicio: primera.numero, elementos: [])
        while i < lineas.count, let marca = Marca(lineas[i]), marca.sangria < primera.sangria + 2, (marca.numero == nil) == (primera.numero == nil),
              !esRegla(lineas[i].trimmingCharacters(in: .whitespaces)) {
            var texto = marca.texto
            var marcada: Bool?
            for (casilla, valor) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where texto.hasPrefix(casilla) {
                marcada = valor
                texto = texto.dropFirst(casilla.count)
            }
            var dentro = [texto]
            i += 1
            while i < lineas.count {
                let linea = lineas[i]
                if linea.allSatisfy(\.isWhitespace) {
                    // Lo de después de una línea en blanco solo es suyo si lleva sangría.
                    guard let siguiente = lineas[i...].first(where: { !$0.allSatisfy(\.isWhitespace) }), sangria(siguiente) >= marca.sangria + 2 else { break }
                    dentro.append("")
                    i += 1
                    continue
                }
                guard sangria(linea) >= marca.sangria + 2 else { break }
                dentro.append(quitarSangria(linea, hasta: marca.contenido))
                i += 1
            }
            lista.elementos.append(.init(marcada: marcada, bloques: analizar(dentro, nivel: nivel + 1)))
            // Entre dos elementos puede haber líneas en blanco, y la numeración sigue.
            var j = i
            while j < lineas.count, lineas[j].allSatisfy(\.isWhitespace) { j += 1 }
            if j > i, j < lineas.count, let otra = Marca(lineas[j]), otra.sangria < primera.sangria + 2, (otra.numero == nil) == (primera.numero == nil),
               !esRegla(lineas[j].trimmingCharacters(in: .whitespaces)) { i = j }
        }
        return lista
    }

    private static func codigoSangrado(_ lineas: [Substring], _ i: inout Int) -> String {
        var dentro: [String] = []
        var vacias = 0
        while i < lineas.count {
            if lineas[i].allSatisfy(\.isWhitespace) {
                vacias += 1
            } else if sangria(lineas[i]) >= 4 {
                dentro += Array(repeating: "", count: vacias) + [String(quitarSangria(lineas[i], hasta: 4))]
                vacias = 0
            } else {
                break
            }
            i += 1
        }
        return dentro.joined(separator: "\n")
    }

    /// `$$…$$` o `\[…\]`, en una línea o en varias.
    private static func formula(_ lineas: [Substring], _ i: inout Int, _ limpia: String) -> String? {
        for (abre, cierra) in [("$$", "$$"), ("\\[", "\\]")] where limpia.hasPrefix(abre) {
            let resto = limpia.dropFirst(abre.count)
            if let fin = resto.range(of: cierra) {
                // Con texto detrás es parte de una frase.
                guard resto[fin.upperBound...].allSatisfy({ ".,;: ".contains($0) }) else { return nil }
                i += 1
                return resto[..<fin.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            var dentro = resto.isEmpty ? [] : [String(resto)]
            var j = i + 1
            while j < lineas.count {
                let linea = lineas[j].trimmingCharacters(in: .whitespaces)
                if let fin = linea.range(of: cierra) {
                    if fin.lowerBound > linea.startIndex { dentro.append(String(linea[..<fin.lowerBound])) }
                    i = j + 1
                    return dentro.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                // Una línea en blanco: aquello no era una fórmula.
                guard !linea.isEmpty else { return nil }
                dentro.append(linea)
                j += 1
            }
            i = j
            return dentro.joined(separator: "\n")
        }
        return nil
    }

    // MARK: - Líneas

    static func sangria(_ linea: Substring) -> Int {
        var ancho = 0
        for c in linea {
            if c == " " { ancho += 1 } else if c == "\t" { ancho += 4 } else { break }
        }
        return ancho
    }

    private static func quitarSangria(_ linea: Substring, hasta tope: Int) -> Substring {
        var (quitado, resto) = (0, linea)
        while quitado < tope, let c = resto.first, c == " " || c == "\t" {
            quitado += c == "\t" ? 4 : 1
            resto = resto.dropFirst()
        }
        return resto
    }

    private static func encabezado(_ linea: String) -> BloqueMarkdownChatVLM? {
        let nivel = linea.prefix { $0 == "#" }.count
        guard (1...6).contains(nivel), linea.dropFirst(nivel).first == " " else { return nil }
        var texto = linea.dropFirst(nivel).trimmingCharacters(in: .whitespaces)
        // «## Título ##»
        let cola = texto.reversed().prefix { $0 == "#" }.count
        if cola > 0, texto.dropLast(cola).last == " " { texto = texto.dropLast(cola).trimmingCharacters(in: .whitespaces) }
        return .encabezado(nivel: nivel, texto: texto)
    }

    private static func esRegla(_ limpia: String) -> Bool {
        let marcas = limpia.filter { $0 != " " }
        return marcas.count >= 3 && Set(marcas).count == 1 && "-*_".contains(marcas.first ?? " ")
    }

    private static func celdasTabla(_ linea: String) -> [String]? {
        let limpia = linea.trimmingCharacters(in: .whitespaces)
        guard limpia.contains("|") else { return nil }
        var celdas: [String] = []
        var celda = ""
        var escapada = false, enCodigo = false
        for caracter in limpia {
            if escapada {
                if caracter != "|" { celda.append("\\") }
                celda.append(caracter)
                escapada = false
            } else if caracter == "\\" {
                escapada = true
            } else if caracter == "|", !enCodigo {
                celdas.append(celda.trimmingCharacters(in: .whitespaces))
                celda = ""
            } else {
                if caracter == "`" { enCodigo.toggle() }
                celda.append(caracter)
            }
        }
        if escapada { celda.append("\\") }
        celdas.append(celda.trimmingCharacters(in: .whitespaces))
        if limpia.hasPrefix("|"), !celdas.isEmpty { celdas.removeFirst() }
        if limpia.hasSuffix("|"), celdas.last?.isEmpty == true { celdas.removeLast() }
        return celdas.count >= 2 || (celdas.count == 1 && limpia.hasPrefix("|") && limpia.hasSuffix("|")) ? celdas : nil
    }

    private static func separadorTabla(_ linea: String) -> [AlineacionTablaMarkdownChatVLM]? {
        guard let celdas = celdasTabla(linea) else { return nil }
        var resultado: [AlineacionTablaMarkdownChatVLM] = []
        for celda in celdas {
            let izquierda = celda.hasPrefix(":"), derecha = celda.count > 1 && celda.hasSuffix(":")
            let guiones = celda.dropFirst(izquierda ? 1 : 0).dropLast(derecha ? 1 : 0)
            guard !guiones.isEmpty, guiones.allSatisfy({ $0 == "-" }) else { return nil }
            resultado.append(izquierda && derecha ? .centro : derecha ? .derecha : .izquierda)
        }
        return resultado
    }
}

/// Lo último de una frase que aún se está escribiendo, sin sus marcas sueltas.
nonisolated enum TextoEnCurso {
    static func cerrado(_ texto: String) -> String {
        var texto = texto
        // `[la guía](https://ejem` se lee «la guía» desde el principio.
        if let abre = texto.lastIndex(of: "["), !texto[abre...].contains("\n") {
            let cola = texto[abre...]
            if let medio = cola.range(of: "](") {
                if !cola[medio.upperBound...].contains(")") {
                    texto = String(texto[..<abre] + cola[cola.index(after: abre)..<medio.lowerBound])
                }
            } else if !cola.contains("]") {
                texto = String(texto[..<abre] + cola.dropFirst())
            } else if cola.hasSuffix("]"), cola.count > 2 {
                texto = String(texto[..<abre] + cola.dropFirst().dropLast())
            }
        }
        if texto.filter({ $0 == "`" }).count % 2 == 1 {
            return texto.hasSuffix("`") ? String(texto.dropLast()) : texto + "`"
        }
        if texto.hasSuffix("*"), !texto.hasSuffix("**") {
            // Media marca de cierre, o el principio de una nueva.
            texto.removeLast()
        }
        if texto.components(separatedBy: "**").count % 2 == 0 {
            return texto.hasSuffix("**") ? String(texto.dropLast(2)) : texto.trimmingCharacters(in: .whitespaces) + "**"
        }
        return texto
    }
}
