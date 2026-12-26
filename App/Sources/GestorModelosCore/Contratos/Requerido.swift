//
//  Requerido.swift — clave declarada por el contrato, con valor que puede ser null
//
//  `Codable` sintetizado usa `decodeIfPresent` para las propiedades opcionales:
//  una clave ausente y un `null` explícito se confunden. El contrato las órdenes
//  de la app declara esas claves como presentes (con `null` cuando el dato es
//  desconocido), así que la decodificación debe distinguir ambos casos.
//

import Foundation

@propertyWrapper
public struct Requerido<Valor: Codable & Sendable>: Codable, Sendable {
    public var wrappedValue: Valor?

    public init(wrappedValue: Valor?) { self.wrappedValue = wrappedValue }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.singleValueContainer()
        // `decode(Optional<Valor>.self)` exige la clave y admite `null` como nil.
        wrappedValue = try contenedor.decode(Optional<Valor>.self)
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        try contenedor.encode(wrappedValue)
    }
}

extension Requerido: Equatable where Valor: Equatable {}
