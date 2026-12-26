//
//  CanonicalizacionJCS.swift — serialización canónica (JCS)
//
//  `objeto(_:)` exige primero el JSON estricto de `EscaneoJSON` y después parsea.
//  `canonico(_:)` da la forma JCS (claves ordenadas por unidades UTF-16, sin espacios
//  y escapes mínimos): sobre ella se firma y es la única que admite el verificador.
//

import Foundation

nonisolated enum CanonicalizacionJCS {
    static func objeto(_ datos: Data) throws -> [String: Any] {
        try EscaneoJSON.validarEstricto(datos)
        guard let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
            throw ErrorJSONCanonico.invalido
        }
        return objeto
    }

    /// Los números que llegan aquí son los enteros que admitió `objeto(_:)`.
    static func canonico(_ valor: Any) throws -> Data {
        var salida = ""
        try escribir(valor, en: &salida)
        return Data(salida.utf8)
    }

    private static func escribir(_ valor: Any, en salida: inout String) throws {
        switch valor {
        case let diccionario as [String: Any]:
            let claves = diccionario.keys.sorted {
                Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16))
            }
            salida += "{"
            for (indice, clave) in claves.enumerated() {
                if indice > 0 { salida += "," }
                escribirCadena(clave, en: &salida)
                salida += ":"
                try escribir(diccionario[clave]!, en: &salida)
            }
            salida += "}"
        case let lista as [Any]:
            salida += "["
            for (indice, elemento) in lista.enumerated() {
                if indice > 0 { salida += "," }
                try escribir(elemento, en: &salida)
            }
            salida += "]"
        case let cadena as String:
            escribirCadena(cadena, en: &salida)
        case let numero as NSNumber:
            if CFGetTypeID(numero) == CFBooleanGetTypeID() {
                salida += numero.boolValue ? "true" : "false"
            } else {
                salida += String(numero.int64Value)
            }
        case is NSNull:
            salida += "null"
        default:
            throw ErrorJSONCanonico.invalido
        }
    }

    private static func escribirCadena(_ cadena: String, en salida: inout String) {
        salida += "\""
        for escalar in cadena.unicodeScalars {
            switch escalar {
            case "\"": salida += "\\\""
            case "\\": salida += "\\\\"
            case "\u{08}": salida += "\\b"
            case "\u{0C}": salida += "\\f"
            case "\n": salida += "\\n"
            case "\r": salida += "\\r"
            case "\t": salida += "\\t"
            default:
                if escalar.value < 0x20 {
                    salida += String(format: "\\u%04x", escalar.value)
                } else {
                    salida.unicodeScalars.append(escalar)
                }
            }
        }
        salida += "\""
    }
}
