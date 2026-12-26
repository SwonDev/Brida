//
//  TextosZona02d.swift — textos visibles de la zona 02d en su catálogo propio
//
//  La tabla «IdiomasZona02d» vive en Resources/IdiomasZona02d.xcstrings para que
//  las cinco zonas de idiomas no choquen. Las claves siguen la convención común
//  de catálogos por zona y los argumentos usan marcadores %@.
//

import Foundation
import GestorModelosCore

/// `nonisolated` para que también puedan llamarlo las proyecciones puras de `DatosPanel`.
nonisolated enum TextosZona02d {
    static let tabla = "IdiomasZona02d"

    /// Texto del catálogo de la zona en el idioma activo, con sus argumentos en orden.
    static func t(_ clave: String, _ argumentos: String..., locale: Locale = IdiomaApp.localeActiva) -> String {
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

    /// Forma singular o plural según la cantidad; ambas variantes viven en el catálogo.
    static func cantidad(_ cantidad: Int, uno: String, varios: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        t(cantidad == 1 ? uno : varios, FormatoNumeros.entero(cantidad, locale: locale), locale: locale)
    }

    /// Une elementos con la conjunción y el separador del idioma activo.
    static func lista(_ elementos: [String], locale: Locale = IdiomaApp.localeActiva) -> String {
        guard let ultimo = elementos.last else { return "" }
        guard elementos.count > 1 else { return ultimo }
        let separador = t("comun.lista-separador", locale: locale)
        let union = t("comun.lista-union", locale: locale)
        return elementos.dropLast().joined(separator: separador) + union + ultimo
    }

    private static func cadenaCatalogo(_ clave: String, locale: Locale) -> String {
        TextosDeCatalogo.texto(clave, valor: clave, tabla: tabla, en: .module, locale: locale)
    }
}
