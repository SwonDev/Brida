//
//  TextosBrida.swift — textos del catálogo de localización de Core
//
//  Los avisos visibles que añade el endurecimiento de la copia no se escriben a
//  mano en cada vista. Viven en `Localizable.xcstrings`, con el texto español
//  como respaldo si la clave faltara, y se piden por esta puerta.
//

import Foundation

public enum TextosBrida {
    /// Texto del catálogo del módulo según el idioma activo. `respaldo` se usa
    /// si falta una clave en algún catálogo.
    public static func texto(_ clave: String, respaldo: String) -> String {
        FormatoNumeros.textoCatalogo(clave, respaldo: respaldo)
    }

    /// Texto con una causa interpolada (`%@`) y marcadores locales.
    public static func texto(_ clave: String, respaldo: String, causa: String) -> String {
        texto(clave, respaldo: respaldo, argumentos: [causa])
    }

    /// Texto con varios marcadores locales (`%@`) en el idioma activo.
    public static func texto(_ clave: String, respaldo: String, argumentos: [String]) -> String {
        let locale = IdiomaApp.localeActiva
        return String(format: FormaPlural.elegir(texto(clave, respaldo: respaldo), argumentos), locale: locale,
                      arguments: argumentos.map { $0 as NSString })
    }

    /// El idioma que la interfaz habla ahora: el mismo que el bundle elige al
    /// traducir una clave con `texto(_:respaldo:)` — el primer idioma preferido
    /// que el bundle traduce, o el suyo si ninguno coincide. El texto dinámico
    /// que no pasa por el catálogo (p. ej. descripciones que llegan del backend)
    /// usa esta fuente para no separarse del idioma de los títulos localizados.
    public static var idiomaVigente: String {
        let disponibles = Bundle.module.localizations
        for preferido in Locale.preferredLanguages {
            let base = preferido.split(separator: "-").first.map(String.init) ?? preferido
            if disponibles.contains(where: { $0.lowercased().hasPrefix(base.lowercased()) }) {
                return base
            }
        }
        return disponibles.first ?? "es"
    }

}
