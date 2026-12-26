//
//  TextosEstilos.swift — textos de la galería de estilos en su catálogo propio
//

import Foundation
import GestorModelosCore

nonisolated enum TextosEstilos {
    static let tabla = "Estilos"

    /// Texto de `Resources/Estilos.xcstrings` en el idioma activo, con sus argumentos en orden.
    static func t(_ clave: String, _ argumentos: String..., locale: Locale = IdiomaApp.localeActiva) -> String {
        let cadena = cadenaCatalogo(clave, locale: locale)
        guard !argumentos.isEmpty else { return cadena }
        return String(format: cadena, arguments: argumentos)
    }

    private static func cadenaCatalogo(_ clave: String, locale: Locale) -> String {
        let codigo = IdiomaApp.codigoCatalogo(for: locale)
        if let ruta = Bundle.module.path(forResource: codigo, ofType: "lproj"),
           let bundle = Bundle(path: ruta) {
            return bundle.localizedString(forKey: clave, value: clave, table: tabla)
        }
        return Bundle.module.localizedString(forKey: clave, value: clave, table: tabla)
    }
}
