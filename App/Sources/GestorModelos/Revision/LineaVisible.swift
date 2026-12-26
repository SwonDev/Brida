//
//  LineaVisible.swift — una línea de código preparada para enseñarla
//
//  El texto viene de un repositorio que puede querer engañar: lo que no se ve o cambia el orden de lectura se escribe
//  con su código, para que se lea lo mismo que se va a ejecutar. El ancho se cuenta en columnas de la letra de código.
//

import Foundation
import GestorModelosCore

nonisolated struct LineaVisible: Sendable, Equatable {
    /// Lo que se enseña de una línea de una vez. Una sola línea puede ocupar megas: el resto se pide.
    static let tope = 2_000
    private static let tabulador = 4

    let texto: String
    /// Los tramos de `texto` escritos con su código en vez de como son, en caracteres.
    let marcas: [Range<Int>]
    /// De ellos, el que añade Brida para decir algo de la línea: no engaña.
    let nota: Range<Int>?
    let columnas: Int

    init(_ original: Substring) {
        // Casi todas las líneas son texto corriente: no hay que mirarlas letra a letra.
        if original.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            texto = String(original)
            marcas = []
            nota = nil
            columnas = original.utf8.count
            return
        }
        var texto = "", marcas: [Range<Int>] = [], columnas = 0, letras = 0
        var anterior: Unicode.Scalar?
        let disfrazadas = Self.disfrazadas(original)
        for (n, letra) in original.enumerated() {
            defer { anterior = letra.unicodeScalars.last }
            if disfrazadas.contains(n), let escalar = letra.unicodeScalars.first {
                let codigo = "\(letra)‹U+\(String(format: "%04X", escalar.value))›"
                texto += codigo
                marcas.append(letras..<letras + codigo.count)
                columnas += codigo.count
                letras += codigo.count
            } else if letra == "\t" {
                let hueco = Self.tabulador - columnas % Self.tabulador
                texto += String(repeating: " ", count: hueco)
                columnas += hueco
                letras += hueco
            } else if let codigo = Self.codigo(letra, tras: anterior) {
                texto += codigo
                marcas.append(letras..<letras + codigo.count)
                columnas += codigo.count
                letras += codigo.count
            } else {
                texto.append(letra)
                columnas += Self.ancho(letra)
                letras += 1
            }
        }
        self.texto = texto
        self.marcas = marcas
        nota = nil
        self.columnas = columnas
    }

    init(_ original: String) { self.init(original[...]) }

    /// La línea con una nota de Brida detrás, para lo que cambia y no se ve.
    init(_ original: Substring, nota: String?) {
        let linea = LineaVisible(original)
        guard let nota else {
            self = linea
            return
        }
        let anadido = " ‹\(nota)›"
        let suya = linea.texto.count + 1..<linea.texto.count + anadido.count
        texto = linea.texto + anadido
        marcas = linea.marcas + [suya]
        self.nota = suya
        columnas = linea.columnas + anadido.reduce(0) { $0 + Self.ancho($1) }
    }

    /// Letras cirílicas y griegas que se dibujan igual que una latina.
    private static let gemelas = Set("аеорсухіјѕһԁԛԝАВЕКМНОРСТУХІЈЅοναΑΒΕΖΗΙΚΜΝΟΡΤΥΧ")

    /// Las que engañan, por su posición: las que comparten palabra con letras latinas (`pаypal` con una «а» rusa no es
    /// `paypal`) y las palabras hechas solo de ellas en una línea que no está en su alfabeto. El mismo criterio con el que
    /// avisa Brida.
    private static func disfrazadas(_ original: Substring) -> Set<Int> {
        var mezcladas: Set<Int> = [], enteras: Set<Int> = [], enPalabra: [Int] = []
        var conLatinas = false, conOtras = false, hayLatinas = false, haySuAlfabeto = false
        func cerrar() {
            if conLatinas { mezcladas.formUnion(enPalabra) } else if !conOtras { enteras.formUnion(enPalabra) }
            (enPalabra, conLatinas, conOtras) = ([], false, false)
        }
        for (n, letra) in original.enumerated() {
            if gemelas.contains(letra) {
                enPalabra.append(n)
            } else if letra.isASCII, letra.isLetter {
                (conLatinas, hayLatinas) = (true, true)
            } else if letra.isLetter {
                conOtras = true
                haySuAlfabeto = haySuAlfabeto || letra.unicodeScalars.contains { (0x370...0x52F).contains($0.value) }
            } else if letra != "_", !letra.isNumber {
                cerrar()
            }
        }
        cerrar()
        return hayLatinas && !haySuAlfabeto ? mezcladas.union(enteras) : mezcladas
    }

    /// Los tramos de `texto`, en caracteres, que hay que obligar a leer de izquierda a derecha: todo lo que no sean letras
    /// hebreas o árabes. Detrás de una de ellas, los signos y los números cambiarían de sitio, y `"אב" == 1` se leería al
    /// revés sin llevar ningún carácter raro.
    static func deIzquierdaADerecha(_ texto: String) -> [Range<Int>] {
        guard texto.unicodeScalars.contains(where: alReves) else { return [] }
        var tramos: [Range<Int>] = [], inicio = 0, n = 0
        for letra in texto {
            if letra.unicodeScalars.contains(where: alReves) {
                if inicio < n { tramos.append(inicio..<n) }
                inicio = n + 1
            }
            n += 1
        }
        if inicio < n { tramos.append(inicio..<n) }
        return tramos
    }

    private static func alReves(_ escalar: Unicode.Scalar) -> Bool {
        switch escalar.value {
        case 0x590...0x8FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFC, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
        default: false
        }
    }

    /// `‹U+202E›` si la letra lleva algo que no se ve o que cambia el orden; `nil` si se puede enseñar.
    private static func codigo(_ letra: Character, tras anterior: Unicode.Scalar?) -> String? {
        var previo = anterior, engana = false, escrito = ""
        let escalares = Array(letra.unicodeScalars)
        for (n, escalar) in escalares.enumerated() {
            if invisible(escalar, tras: previo, antesDe: n + 1 < escalares.count ? escalares[n + 1] : nil) {
                engana = true
                escrito += "‹U+\(String(format: "%04X", escalar.value))›"
            } else {
                escrito.unicodeScalars.append(escalar)
            }
            previo = escalar
        }
        return engana ? escrito : nil
    }

    /// Los mismos de los que avisa Brida al buscar caracteres invisibles, y los de control.
    static func invisible(_ escalar: Unicode.Scalar, tras anterior: Unicode.Scalar?, antesDe siguiente: Unicode.Scalar?) -> Bool {
        switch escalar.value {
        // Unen letras de algunas escrituras y las partes de un emoji. Detrás de otra cosa no unen nada.
        case 0x200C, 0x200D:
            return !(anterior.map(seUne) ?? false)
        // Piden el dibujo en color o en negro de un símbolo, o de un número dentro de una tecla.
        case 0xFE0E, 0xFE0F:
            guard let anterior else { return true }
            return "0123456789#*".unicodeScalars.contains(anterior) ? siguiente?.value != 0x20E3 : !esSimbolo(anterior)
        case 0xAD, 0x34F, 0x61C, 0x115F...0x1160, 0x17B4...0x17B5, 0x180B...0x180F, 0x200B...0x200F, 0x2028...0x202E,
             0x2060...0x206F, 0x3164, 0xFE00...0xFE0D, 0xFEFF, 0xFFA0, 0xFFF0...0xFFFB, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A, 0xE0000...0xE0FFF:
            return true
        // Un salto de línea no puede estar en una línea, pero sí en el nombre de un archivo.
        case 0...8, 0xA...0x1F, 0x7F...0x9F:
            return true
        default:
            return false
        }
    }

    /// Árabe, hebreo, las escrituras de la India y del sudeste de Asia, y los emojis.
    private static func seUne(_ escalar: Unicode.Scalar) -> Bool {
        switch escalar.value {
        case 0xFE0F, 0x590...0xDFF, 0x1000...0x109F, 0x1780...0x17B3, 0x17B6...0x17FF, 0x1820...0x18AF, 0xA840...0xA8FF,
             0xFB1D...0xFDFF, 0xFE70...0xFEFC: true
        default: esSimbolo(escalar)
        }
    }

    private static func esSimbolo(_ escalar: Unicode.Scalar) -> Bool {
        switch escalar.value {
        case 0x3000, 0x3164: false
        case 0xA9, 0xAE, 0x203C, 0x2049, 0x2122...0x3299, 0x1F000...0x1FAFF: true
        default: false
        }
    }

    /// Las letras chinas, japonesas y coreanas y los emojis ocupan dos columnas.
    static func ancho(_ letra: Character) -> Int {
        guard let escalar = letra.unicodeScalars.first else { return 0 }
        switch escalar.value {
        case ..<0x1100: return 1
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD: return 2
        default: return escalar.properties.isEmojiPresentation ? 2 : 1
        }
    }

    /// Parte el texto en renglones de `ancho` columnas, por un espacio si lo hay cerca del final. Los que siguen al
    /// primero entran `sangria` columnas.
    func renglones(ancho: Int, sangria: Int = 2) -> [Range<Int>] {
        guard columnas > ancho, ancho > sangria + 1 else { return [0..<texto.count] }
        let letras = Array(texto)
        var renglones: [Range<Int>] = [], inicio = 0, usadas = 0, espacio: Int?
        var i = 0
        while i < letras.count {
            let cabe = renglones.isEmpty ? ancho : ancho - sangria
            let suyo = columnas == letras.count ? 1 : Self.ancho(letras[i])
            if usadas + suyo > cabe, i > inicio {
                let corte = espacio.flatMap { $0 - inicio > cabe * 2 / 3 ? $0 : nil } ?? i
                renglones.append(inicio..<corte)
                (inicio, i, usadas, espacio) = (corte, corte, 0, nil)
                continue
            }
            usadas += suyo
            i += 1
            if letras[i - 1] == " " { espacio = i }
        }
        renglones.append(inicio..<letras.count)
        return renglones
    }

    /// Cuántos renglones ocupa, sin hacerlos si se ve a simple vista que es uno.
    func alto(ancho: Int) -> Int { columnas <= ancho ? 1 : renglones(ancho: ancho).count }
}

/// Cómo acaba una línea. No se ve, y es lo único que cambia en muchas.
nonisolated enum FinDeLinea: Sendable {
    case normal, windows, sinSalto

    /// Lo que dice la línea, y cómo acaba.
    static func separar(_ linea: LineaCambio) -> (cuerpo: Substring, fin: FinDeLinea) {
        let (cuerpo, windows) = sinRetorno(linea.texto)
        return (cuerpo, windows ? .windows : linea.sinSalto ? .sinSalto : .normal)
    }

    /// Quita el retorno que ponen los programas de Windows antes del salto.
    static func sinRetorno(_ texto: String) -> (cuerpo: Substring, tenia: Bool) {
        guard texto.utf8.last == 0x0D else { return (texto[...], false) }
        return (texto[..<texto.utf8.index(before: texto.utf8.endIndex)], true)
    }

    /// Cómo acaban las líneas del archivo: como las que siguen igual o, si no hay, como las que había. `nil` si es nuevo.
    static func corriente(_ trozos: [TrozoCambio]) -> FinDeLinea? {
        for tipo in [LineaCambio.Tipo.igual, .menos] {
            var windows = 0, todas = 0
            for trozo in trozos {
                for linea in trozo.lineas where linea.tipo == tipo {
                    todas += 1
                    if sinRetorno(linea.texto).tenia { windows += 1 }
                }
            }
            if todas > 0 { return windows * 2 > todas ? .windows : .normal }
        }
        return nil
    }

    /// Lo que hay que decir de una línea sin pareja: que no acaba como las demás.
    static func nota(_ linea: LineaCambio, corriente: FinDeLinea?) -> String? {
        guard let corriente else { return nil }
        let fin = separar(linea).fin
        return switch fin {
        case .sinSalto: TextosRevision.t("fin.sin-salto")
        case .windows: corriente == .windows ? nil : TextosRevision.t("fin.windows")
        case .normal: corriente == .windows ? TextosRevision.t("fin.normal") : nil
        }
    }

    /// Lo que hay que decir de una línea y su pareja porque a la vista son iguales, o acaban distinto.
    static func notas(_ antes: LineaCambio, _ ahora: LineaCambio) -> (antes: String?, ahora: String?) {
        let (a, finA) = separar(antes), (b, finB) = separar(ahora)
        func nota(_ fin: FinDeLinea) -> String? {
            switch fin {
            case .sinSalto: TextosRevision.t("fin.sin-salto")
            case .windows: TextosRevision.t("fin.windows")
            // El corriente solo se nombra frente al de Windows.
            case .normal: finA == .windows || finB == .windows ? TextosRevision.t("fin.normal") : nil
            }
        }
        if finA != finB { return (nota(finA), nota(finB)) }
        guard a == b else { return (nil, nil) }
        // Las mismas letras se pueden escribir de dos formas: una ñ, o una n y su tilde. Y si llegan iguales, lo que cambia
        // son bytes que no son texto.
        let clave = a.unicodeScalars.elementsEqual(b.unicodeScalars) ? "fin.ilegible" : "fin.otra-forma"
        return (TextosRevision.t(clave), TextosRevision.t(clave))
    }
}

/// En qué se diferencian dos versiones de una misma línea.
nonisolated enum DiferenciaLinea {
    /// Los tramos que cambian en cada una, en caracteres; vacíos si se parecen tan poco que señalarlos no ayuda.
    static func tramos(antes: String, ahora: String) -> (antes: Range<Int>, ahora: Range<Int>)? {
        let a = Array(antes), b = Array(ahora)
        guard !a.isEmpty, !b.isEmpty, a != b, max(a.count, b.count) <= LineaVisible.tope else { return nil }
        var inicio = 0
        while inicio < min(a.count, b.count), a[inicio] == b[inicio] { inicio += 1 }
        // A mitad de palabra se señala la palabra entera.
        while inicio > 0, dePalabra(a[inicio - 1]), (inicio < a.count && dePalabra(a[inicio]))
            || (inicio < b.count && dePalabra(b[inicio])) { inicio -= 1 }
        var fin = 0
        while fin < min(a.count, b.count) - inicio, a[a.count - 1 - fin] == b[b.count - 1 - fin] { fin += 1 }
        while fin > 0, dePalabra(a[a.count - fin]), (a.count - fin > inicio && dePalabra(a[a.count - fin - 1]))
            || (b.count - fin > inicio && dePalabra(b[b.count - fin - 1])) { fin -= 1 }
        // La sangría no cuenta: dos líneas distintas también empiezan por espacios.
        let comunes = a.prefix(inicio).drop { $0 == " " }.count + fin
        let utiles = max(a.drop { $0 == " " }.count, b.drop { $0 == " " }.count)
        guard comunes * 3 >= utiles else { return nil }
        return (inicio..<a.count - fin, inicio..<b.count - fin)
    }

    private static func dePalabra(_ letra: Character) -> Bool { letra.isLetter || letra.isNumber || letra == "_" }
}
