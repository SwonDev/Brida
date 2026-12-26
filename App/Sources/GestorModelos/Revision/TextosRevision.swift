//
//  TextosRevision.swift — textos de la revisión de cambios, en los tres idiomas de Brida
//

import Foundation
import GestorModelosCore

nonisolated enum TextosRevision {
    static let tabla = "Revision"

    /// El texto de `clave` en el idioma de la app; los `%@` se cambian por los argumentos.
    static func t(_ clave: String, _ argumentos: Any..., locale: Locale = IdiomaApp.localeActiva) -> String {
        let plantilla = cadenaCatalogo(clave, locale: locale)
        guard !argumentos.isEmpty else { return plantilla }
        let textos = argumentos.map { String(describing: $0) }
        return String(format: FormaPlural.elegir(plantilla, textos), locale: locale, arguments: textos.map { $0 as NSString })
    }

    private static func cadenaCatalogo(_ clave: String, locale: Locale) -> String {
        let codigo = IdiomaApp.codigoCatalogo(for: locale)
        if let ruta = Bundle.module.path(forResource: codigo, ofType: "lproj"), let bundle = Bundle(path: ruta) {
            return bundle.localizedString(forKey: clave, value: clave, table: tabla)
        }
        return Bundle.module.localizedString(forKey: clave, value: clave, table: tabla)
    }
}
