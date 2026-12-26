//
//  PalabrasServicio.swift — estados, pasos y tipos de una palabra que el servicio da en español
//
//  Son valores para el programa («completado», «instalar_motor») y no se traducen al responder: aquí se nombran
//  al pintarlos.
//

import Foundation

public enum PalabrasServicio {
    /// Lo que se enseña en lugar de `crudo`, con la inicial en mayúscula.
    public static func texto(_ crudo: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        let limpio = crudo.trimmingCharacters(in: .whitespacesAndNewlines)
        let clave = "servicio.palabra." + String(limpio.lowercased().map { $0 == "-" || $0.isWhitespace ? "_" : $0 })
        let dicho = TextosZona02e.t(clave, locale: locale)
        guard dicho == clave else { return dicho }
        let frase = FrasesServicio.compartidas.t(limpio.replacingOccurrences(of: "_", with: " "), locale: locale)
        return frase.prefix(1).uppercased() + frase.dropFirst()
    }

    /// Una unidad del servicio: «pasos», «imágenes/s». Lo que no es una palabra («ms», «GB») se queda como está.
    public static func unidad(_ cruda: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        let clave = "servicio.unidad." + cruda.lowercased().replacing(" ", with: "_")
        let dicha = TextosZona02e.t(clave, locale: locale)
        return dicha == clave ? cruda : dicha
    }
}
