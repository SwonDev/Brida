//
//  IdiomasModelo.swift — si el autor de un modelo dice que habla el idioma de la app
//
//  Sale de lo que declara en su repositorio. Que no lo declare no prueba que no lo hable: por eso se dice así, y no
//  se esconde ni se descarta ningún modelo.
//

import Foundation

public enum IdiomasModelo {
    /// Nil si declara el idioma de la app, si se dice multilingüe o si no se sabe qué declara.
    public static func aviso(_ idiomas: [String]?, locale: Locale = IdiomaApp.localeActiva) -> String? {
        guard let idiomas else { return nil }
        if idiomas.isEmpty { return FormatoNumeros.textoCatalogo("idiomas.sin-dato", locale: locale) }
        let propio = String(IdiomaApp.codigoCatalogo(for: locale).prefix(2))
        guard !idiomas.contains(propio), !idiomas.contains("multilingual") else { return nil }
        return FormatoNumeros.textoCatalogo("idiomas.no-declara", locale: locale)
    }
}
