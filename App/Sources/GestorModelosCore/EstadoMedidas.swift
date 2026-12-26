//
//  EstadoMedidas.swift — estado explícito de la lectura de `medidas`
//
//  Un fallo de lectura no es «sin benchmark»: se distingue de una respuesta
//  vacía válida y conserva el último snapshot, marcado como desactualizado.
//

import Foundation

public enum EstadoMedidas: Sendable, Equatable {
    case sinLeer
    case cargando(previa: RespuestaMedidas?)
    case disponible(RespuestaMedidas)
    /// Respuesta válida sin ningún benchmark publicado.
    case vacio
    case error(String, previa: RespuestaMedidas?)

    /// Último snapshot conocido; durante una carga o tras un fallo es el anterior.
    public var snapshot: RespuestaMedidas? {
        switch self {
        case .disponible(let respuesta): return respuesta
        case .cargando(let previa), .error(_, let previa): return previa
        case .sinLeer, .vacio: return nil
        }
    }

    public var motivoFallo: String? {
        if case .error(let motivo, _) = self { return motivo }
        return nil
    }

    /// Lo que deben saber las presentaciones para no confundir fallo con ausencia.
    public var lectura: LecturaMedidas {
        guard case .error(_, let previa) = self else { return .correcta }
        return previa == nil ? .falloSinSnapshot : .falloConSnapshotPrevio
    }

    public static func resultado(_ respuesta: RespuestaMedidas) -> EstadoMedidas {
        respuesta.porModelo.isEmpty ? .vacio : .disponible(respuesta)
    }
}
