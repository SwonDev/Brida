//
//  LectorJSON.swift — piezas simples de un JSON estricto
//
//  Cadenas, literales y números enteros, byte a byte. La estructura (objetos y
//  listas) la recorre `EscaneoJSON`.
//

import Foundation

nonisolated struct LectorJSON {
    /// Mayor entero que JCS representa sin pérdida (2^53−1).
    private static let enteroSeguro: UInt = 9_007_199_254_740_991

    let bytes: [UInt8]
    var indice = 0

    var fin: Bool { indice == bytes.count }
    var actual: UInt8? { indice < bytes.count ? bytes[indice] : nil }
    private var enDigito: Bool { actual.map { (48...57).contains($0) } ?? false }

    mutating func saltarEspacios() {
        while let byte = actual,
              byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
            indice += 1
        }
    }

    /// Salta espacios y, si el siguiente byte es `signo`, lo consume.
    mutating func consumir(_ signo: Unicode.Scalar) -> Bool {
        saltarEspacios()
        guard actual == UInt8(ascii: signo) else { return false }
        indice += 1
        return true
    }

    /// Cadena, `true`, `false`, `null` o número.
    mutating func valorSimple() throws {
        switch actual {
        case UInt8(ascii: "\""): _ = try cadena()
        case UInt8(ascii: "t"): try literal("true")
        case UInt8(ascii: "f"): try literal("false")
        case UInt8(ascii: "n"): try literal("null")
        default: try numero()
        }
    }

    private mutating func literal(_ esperado: String) throws {
        for byte in esperado.utf8 {
            guard actual == byte else { throw ErrorJSONCanonico.invalido }
            indice += 1
        }
    }

    /// Solo enteros: una fracción o un exponente no tienen forma canónica aquí.
    private mutating func numero() throws {
        let inicio = indice
        if actual == UInt8(ascii: "-") { indice += 1 }
        guard enDigito else { throw ErrorJSONCanonico.invalido }
        if actual == UInt8(ascii: "0") {
            indice += 1
            guard !enDigito else { throw ErrorJSONCanonico.invalido }
        } else {
            while enDigito { indice += 1 }
        }
        let esDecimal = actual == UInt8(ascii: ".") || actual == UInt8(ascii: "e")
            || actual == UInt8(ascii: "E")
        guard !esDecimal,
              let entero = Int(String(decoding: bytes[inicio..<indice], as: UTF8.self)),
              entero.magnitude <= Self.enteroSeguro else {
            throw ErrorJSONCanonico.numeroNoSoportado
        }
    }

    /// Cadena con escapes válidos, sin caracteres de control crudos y decodificada
    /// como UTF-8 real; un par sustituto incompleto es inválido.
    mutating func cadena() throws -> String {
        indice += 1
        var salida: [UInt8] = []
        while let byte = actual {
            if byte == UInt8(ascii: "\"") {
                indice += 1
                guard let texto = String(validating: salida, as: UTF8.self) else {
                    throw ErrorJSONCanonico.invalido
                }
                return texto
            }
            if byte < 0x20 { throw ErrorJSONCanonico.invalido }
            if byte != UInt8(ascii: "\\") {
                salida.append(byte)
                indice += 1
                continue
            }
            indice += 1
            guard let escape = actual else { throw ErrorJSONCanonico.invalido }
            switch escape {
            case UInt8(ascii: "\""): salida.append(0x22)
            case UInt8(ascii: "\\"): salida.append(0x5C)
            case UInt8(ascii: "/"): salida.append(0x2F)
            case UInt8(ascii: "b"): salida.append(0x08)
            case UInt8(ascii: "f"): salida.append(0x0C)
            case UInt8(ascii: "n"): salida.append(0x0A)
            case UInt8(ascii: "r"): salida.append(0x0D)
            case UInt8(ascii: "t"): salida.append(0x09)
            case UInt8(ascii: "u"):
                salida.append(contentsOf: String(try escalar()).utf8)
                continue
            default:
                throw ErrorJSONCanonico.invalido
            }
            indice += 1
        }
        throw ErrorJSONCanonico.invalido
    }

    /// `indice` apunta a la `u` de `\uXXXX`; empareja el sustituto bajo si lo hay.
    private mutating func escalar() throws -> UnicodeScalar {
        guard let alto = valorHexadecimal(desde: indice + 1) else {
            throw ErrorJSONCanonico.invalido
        }
        indice += 5
        if (0xD800...0xDBFF).contains(alto) {
            guard indice + 1 < bytes.count, bytes[indice] == UInt8(ascii: "\\"),
                  bytes[indice + 1] == UInt8(ascii: "u"),
                  let bajo = valorHexadecimal(desde: indice + 2),
                  (0xDC00...0xDFFF).contains(bajo),
                  let combinado = UnicodeScalar(0x10000 + ((alto - 0xD800) << 10) + (bajo - 0xDC00))
            else { throw ErrorJSONCanonico.invalido }
            indice += 6
            return combinado
        }
        guard let escalar = UnicodeScalar(alto) else { throw ErrorJSONCanonico.invalido }
        return escalar
    }

    private func valorHexadecimal(desde inicio: Int) -> UInt32? {
        guard inicio + 3 < bytes.count else { return nil }
        var valor: UInt32 = 0
        for byte in bytes[inicio..<(inicio + 4)] {
            guard let digito = Character(Unicode.Scalar(byte)).hexDigitValue else { return nil }
            valor = valor << 4 | UInt32(digito)
        }
        return valor
    }
}
