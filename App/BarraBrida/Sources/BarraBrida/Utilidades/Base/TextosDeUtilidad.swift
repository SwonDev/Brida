//
//  TextosDeUtilidad.swift — un catálogo de textos por utilidad
//
//  Cada utilidad lleva el suyo (`Resources/Utilidad<Nombre>.xcstrings`): dos personas pueden construir dos a la vez sin
//  tocar el mismo archivo.
//

import Foundation
import GestorModelosCore

protocol TextosDeUtilidad {
    /// El nombre del `.xcstrings`, sin extensión.
    static var tabla: String { get }
}

extension TextosDeUtilidad {
    /// El texto en el idioma de la app, con sus `%@` puestos y su plural elegido.
    static func t(_ clave: String, _ argumentos: Any..., locale: Locale = IdiomaApp.localeActiva) -> String {
        let codigo = IdiomaApp.codigoCatalogo(for: locale)
        let idioma = Bundle.module.path(forResource: codigo, ofType: "lproj").flatMap(Bundle.init(path:)) ?? Bundle.module
        let plantilla = idioma.localizedString(forKey: clave, value: clave, table: tabla)
        guard !argumentos.isEmpty else { return plantilla }
        let textos = argumentos.map { String(describing: $0) }
        return String(format: FormaPlural.elegir(plantilla, textos), locale: locale, arguments: textos.map { $0 as NSString })
    }
}

/// Lo común a todas: la pestaña, la lista para elegir, los permisos y los atajos.
enum TextosUtilidades: TextosDeUtilidad {
    static let tabla = "UtilidadesBarra"
}
