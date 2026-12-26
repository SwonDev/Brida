//
//  MemoriaEnReposo.swift — lo que ocupa ahora un modelo que ha soltado sus pesos y lo que ocupará al contestar
//
//  Splash suelta los pesos cuando nadie lo usa y los vuelve a leer al contestar: «0,9 GB» es verdad, pero sola engaña. La tarjeta,
//  la ficha, la barra y el widget lo cuentan con estas mismas frases.
//

import Foundation

public struct MemoriaEnReposo: Sendable, Equatable {
    public let ahoraGib: Double
    public let alUsarGib: Double

    /// Nil si el modelo no está en reposo o no se sabe lo que ocupará.
    public init?(enReposo: Bool, ahoraGib: Double?, alUsarGib: Double?) {
        guard enReposo, let ahoraGib, let alUsarGib, ahoraGib.isFinite, alUsarGib.isFinite, alUsarGib > ahoraGib else { return nil }
        self.ahoraGib = ahoraGib
        self.alUsarGib = alUsarGib
    }

    /// «En reposo: 0,9 GB ahora, hasta 36 GB al contestar».
    public func frase(locale: Locale = IdiomaApp.localeActiva) -> String { texto("memoria.reposo.frase", locale) }

    /// «0,9 → 36 GB», para una columna o el widget.
    public func corta(locale: Locale = IdiomaApp.localeActiva) -> String {
        "\(FormatoNumeros.decimal(ahoraGib, fraccion: 0...1, locale: locale)) → \(FormatoNumeros.gib(alUsarGib, locale: locale))"
    }

    /// «Hasta 36 GB al contestar», debajo de la cifra de ahora.
    public func alContestar(locale: Locale = IdiomaApp.localeActiva) -> String {
        String(format: FormatoNumeros.textoCatalogo("memoria.reposo.al-contestar", locale: locale), FormatoNumeros.gib(alUsarGib, locale: locale))
    }

    private func texto(_ clave: String, _ locale: Locale) -> String {
        String(format: FormatoNumeros.textoCatalogo(clave, locale: locale),
               FormatoNumeros.gib(ahoraGib, locale: locale), FormatoNumeros.gib(alUsarGib, locale: locale))
    }
}

extension ModeloSnapshot {
    public var memoriaEnReposo: MemoriaEnReposo? {
        MemoriaEnReposo(enReposo: activo && enReposo == true, ahoraGib: ramGib, alUsarGib: alUsarGib)
    }
}
