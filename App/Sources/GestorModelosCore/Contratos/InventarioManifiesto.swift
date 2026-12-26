//
//  InventarioManifiesto.swift — fotografía exportable del inventario
//

import Foundation

/// La fotografía publica solo `usa` en algunas versiones del backend; los
/// detalles opcionales no deben invalidar un manifiesto válido.
public struct RedManifiesto: Codable, Sendable, Equatable {
    public let usa: Bool
    @Tolerante public var proveedores: [String]? = nil
    @Tolerante public var peticionesEstimadas: Int? = nil
    @Tolerante public var costeConocido: String? = nil

    public enum CodingKeys: String, CodingKey {
        case usa, proveedores
        case peticionesEstimadas = "peticiones_estimadas"
        case costeConocido = "coste_conocido"
    }
}

/// Respuesta de `inventario-manifiesto --json`. Las filas reutilizan el esquema
/// cerrado exportado: los campos desconocidos del backend no se copian al
/// documento de Brida.
public struct RespuestaInventarioManifiesto: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let generado: String
    public let manifiesto: [ModeloManifiesto]
    @ListaTolerante public var sinOrigen: [ModeloSinOrigenManifiesto]? = nil
    public let red: RedManifiesto
    public let leeLlavero: Bool
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case generado, manifiesto, red, error
        case versionContrato = "version_contrato"
        case sinOrigen = "sin_origen"
        case leeLlavero = "lee_llavero"
    }
}
