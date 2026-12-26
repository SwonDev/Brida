//
//  TextosZona02a.swift — textos visibles de la zona 02a en su catálogo propio
//
//  La tabla «IdiomasZona02a» vive en Resources/IdiomasZona02a.xcstrings para
//  que las cinco zonas de idiomas no choquen. Las claves siguen la convención
//  del catálogo de textos y los argumentos usan marcadores %@.
//

import Foundation
import GestorModelosCore

nonisolated enum TextosZona02a {
    static let tabla = "IdiomasZona02a"

    /// Texto del catálogo de la zona en el idioma activo, con sus argumentos.
    /// Los %@ se sustituyen en orden; el resto de % se conserva tal cual.
    static func t(_ clave: String, _ argumentos: String..., locale: Locale = IdiomaApp.localeActiva) -> String {
        sustituir(cadenaCatalogo(clave, locale: locale), con: argumentos)
    }

    /// Recurso localizado para APIs que piden LocalizedStringResource.
    static func recurso(_ clave: String, _ argumentos: String..., locale: Locale = IdiomaApp.localeActiva) -> LocalizedStringResource {
        LocalizedStringResource(stringLiteral: sustituir(cadenaCatalogo(clave, locale: locale), con: argumentos))
    }

    private static func sustituir(_ cadena: String, con argumentos: [String]) -> String {
        guard !argumentos.isEmpty else { return cadena }
        var resultado = ""
        var restante = FormaPlural.elegir(cadena, argumentos)[...]
        var indice = argumentos.startIndex
        while let marca = restante.range(of: "%@") {
            resultado += restante[..<marca.lowerBound]
            if indice < argumentos.endIndex {
                resultado += argumentos[indice]
                indice += 1
            } else {
                resultado += "%@"
            }
            restante = restante[marca.upperBound...]
        }
        resultado += restante
        return resultado
    }

    private static func cadenaCatalogo(_ clave: String, locale: Locale) -> String {
        TextosDeCatalogo.texto(clave, valor: clave, tabla: tabla, en: .module, locale: locale)
    }
}
