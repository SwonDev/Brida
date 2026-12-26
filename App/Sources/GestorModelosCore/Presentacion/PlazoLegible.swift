//
//  PlazoLegible.swift — segundos que se le pueden decir a una persona
//

import Foundation

extension Int {
    /// Más allá, un plazo no informa de nada: es una descarga casi parada o un dato roto.
    public static let plazoMaximo = 99 * 3600

    /// Segundos enteros, hacia arriba. `nil` si el cálculo no da un plazo que se pueda decir. Convertir sin mirar el
    /// resultado de dividir entre una velocidad cierra la app cuando no cabe en un entero.
    public init?(plazo segundos: Double, hasta tope: Int = Int.plazoMaximo) {
        guard segundos >= 0, segundos <= Double(tope) else { return nil }   // tampoco vale «no es un número»
        self = Int(segundos.rounded(.up))
    }
}
