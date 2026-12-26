//
// TextosZona02e.swift — catálogo de textos compartidos de la zona 02e.
//
import Foundation

public enum TextosZona02e {
    public static let tabla = "IdiomasZona02e"

    /// Resuelve una clave para el idioma activo y sustituye los argumentos `%@`.
    public static func t(_ clave: String, _ argumentos: Any..., locale: Locale = IdiomaApp.localeActiva) -> String {
        let plantilla = cadenaCatalogo(clave, locale: locale)
        guard !argumentos.isEmpty else { return plantilla }
        let textos = argumentos.map { String(describing: $0) }
        return String(format: FormaPlural.elegir(plantilla, textos), locale: locale, arguments: textos.map { $0 as NSString })
    }

    private static func cadenaCatalogo(_ clave: String, locale: Locale) -> String {
        TextosDeCatalogo.texto(clave, valor: clave, tabla: tabla, en: .module, locale: locale)
    }
}
