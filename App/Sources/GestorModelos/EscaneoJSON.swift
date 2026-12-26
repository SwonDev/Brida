//
//  EscaneoJSON.swift — validación estricta de JSON
//
//  Valida el documento recibido, en una sola pasada y antes de `JSONSerialization` y
//  `JSONDecoder`: gramática estricta (sin comas finales ni restos), UTF-8 válido,
//  claves sin repetir, solo enteros en ±(2^53−1) y profundidad acotada. Fuera de las
//  cadenas solo se admite la sintaxis ASCII, así que un BOM, UTF-16, UTF-32 o
//  cualquier byte sin tokenizar invalidan el documento. Pila explícita, sin recursión.
//

import Foundation

nonisolated enum ErrorJSONCanonico: Error, Equatable {
    case invalido
    case duplicado(String)
    case profundidad
    case numeroNoSoportado
}

nonisolated enum EscaneoJSON {
    static let profundidadMaxima = 16

    static func validarEstricto(_ datos: Data) throws {
        var lector = LectorJSON(bytes: [UInt8](datos))
        // Un nivel por contenedor abierto: las claves vistas si es objeto, `nil` si es lista.
        var abiertos: [Set<String>?] = []
        while true {
            lector.saltarEspacios()
            let esObjeto = lector.actual == UInt8(ascii: "{")
            if esObjeto || lector.actual == UInt8(ascii: "[") {
                guard abiertos.count < profundidadMaxima else { throw ErrorJSONCanonico.profundidad }
                lector.indice += 1
                if !lector.consumir(esObjeto ? "}" : "]") {
                    abiertos.append(esObjeto ? [] : nil)
                    if esObjeto { try leerClave(&lector, en: &abiertos) }
                    continue
                }
            } else {
                try lector.valorSimple()
            }
            // Tras un valor: cierres hasta la siguiente coma o el final del documento.
            while !lector.consumir(",") {
                guard let nivel = abiertos.last else {
                    guard lector.fin else { throw ErrorJSONCanonico.invalido }
                    return
                }
                guard lector.consumir(nivel == nil ? "]" : "}") else { throw ErrorJSONCanonico.invalido }
                abiertos.removeLast()
            }
            guard let nivel = abiertos.last else { throw ErrorJSONCanonico.invalido }
            if nivel != nil { try leerClave(&lector, en: &abiertos) }
        }
    }

    private static func leerClave(_ lector: inout LectorJSON, en abiertos: inout [Set<String>?]) throws {
        lector.saltarEspacios()
        guard lector.actual == UInt8(ascii: "\"") else { throw ErrorJSONCanonico.invalido }
        let clave = try lector.cadena()
        guard abiertos[abiertos.count - 1]?.insert(clave).inserted == true else {
            throw ErrorJSONCanonico.duplicado(clave)
        }
        guard lector.consumir(":") else { throw ErrorJSONCanonico.invalido }
    }
}
