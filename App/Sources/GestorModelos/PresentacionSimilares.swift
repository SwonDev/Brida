//
//  PresentacionSimilares.swift — lo que el panel «Similares» pone en pantalla
//
//  El estado `BusquedaSimilares` ya conserva modo, procedencia, modelo y
//  dimensiones sin guardar rutas ni hashes. Aquí solo se formatean para la
//  lectura: funciones puras, sin vistas, para que la presentación se pueda
//  comprobar con pruebas. El motivo del botón deshabilitado deja de vivir solo
//  en el tooltip y pasa a una línea visible.
//

import Foundation

/// Metadatos legibles de la búsqueda actual. Nada de rutas ni hashes.
struct MetadatosSimilares: Equatable {
    let modo: String?
    let procedencia: String?
    let modelo: String?
    let dimensiones: Int?

    /// Una sola línea, con solo los campos que tienen dato; `nil` si no hay nada.
    /// Los nombres van delante para que la cifra no quede sin procedencia.
    var linea: String? {
        var partes: [String] = []
        if let modo, !modo.isEmpty { partes.append(TextosZona02b.texto("zona02b.presentacionsimilaresswift.001", [String(describing: (modo))])) }
        if let procedencia, !procedencia.isEmpty { partes.append(TextosZona02b.texto("zona02b.presentacionsimilaresswift.002", [String(describing: (procedencia))])) }
        if let modelo, !modelo.isEmpty { partes.append(TextosZona02b.texto("zona02b.presentacionsimilaresswift.003", [String(describing: (modelo))])) }
        if let dimensiones, dimensiones > 0 { partes.append(TextosZona02b.texto("zona02b.presentacionsimilaresswift.004", [String(describing: (dimensiones))])) }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }
}

/// Motivo visible bajo el campo cuando «Buscar similares» está deshabilitado.
enum MotivoBotonSimilares {
    /// Los estados que ya explican su causa en la línea de estado no se repiten.
    static func visible(estadoExplicado: Bool, textoValido: Bool, ocupado: Bool) -> String? {
        if estadoExplicado { return nil }
        if !textoValido { return TextosZona02b.texto("zona02b.presentacionsimilaresswift.005") }
        if ocupado { return TextosZona02b.texto("zona02b.presentacionsimilaresswift.006") }
        return nil
    }
}
