//
//  IdiomasZona02b.swift — textos localizados de la zona 02b
//
//  Lee el catálogo propio de la zona (`IdiomasZona02b.xcstrings`) con el idioma
//  activo de Brida. Así las cinco zonas de la interfaz no chocan en
//  `Localizable.xcstrings` y cada texto sigue al selector al instante.
//

import Foundation
import GestorModelosCore

nonisolated enum TextosZona02b {
    static let tabla = "IdiomasZona02b"

    /// Texto del catálogo de la zona. Los `%@` se sustituyen por `argumentos`
    /// en orden; el resto de `%` se conserva tal cual.
    static func texto(_ clave: String, _ argumentos: [String] = [], locale: Locale = IdiomaApp.localeActiva) -> String {
        let cadena = cadenaCatalogo(clave, locale: locale)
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

    /// Recurso localizado para APIs que piden `LocalizedStringResource`.
    static func recurso(_ clave: String, _ argumentos: [String] = [], locale: Locale = IdiomaApp.localeActiva) -> LocalizedStringResource {
        LocalizedStringResource(stringLiteral: texto(clave, argumentos, locale: locale))
    }

    /// Forma singular o plural según la cantidad, con ambas variantes en el catálogo.
    static func cantidad(_ cantidad: Int, uno: String, varios: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        texto(cantidad == 1 ? uno : varios, [FormatoNumeros.entero(cantidad, locale: locale)], locale: locale)
    }

    private static func cadenaCatalogo(_ clave: String, locale: Locale) -> String {
        TextosDeCatalogo.texto(clave, valor: clave, tabla: tabla, en: .module, locale: locale)
    }
}
