//
//  TamanoTextoBrida.swift — cuánto crece la letra, igual en la app, la barra de menús y el widget
//

import Foundation

public enum TamanoTextoBrida: String, CaseIterable, Codable, Comparable, Sendable {
    case estandar, amplio, grande, muyGrande, maximo

    /// Dónde se guarda dentro de las preferencias de Brida. La barra de menús, que es otro proceso, lo lee de ahí.
    public static let clavePreferencia = "tamanoTexto"

    /// La letra más pequeña de Brida: por debajo, una frase en gris no se lee de un vistazo.
    public static let minimo: CGFloat = 11

    public static func guardado(en defaults: UserDefaults) -> TamanoTextoBrida {
        TamanoTextoBrida(rawValue: defaults.string(forKey: clavePreferencia) ?? "") ?? .estandar
    }

    /// El cuerpo que toma una letra pensada a `base` puntos. El mínimo se aplica antes de crecer: una letra pequeña
    /// crece lo mismo que las demás.
    public func puntos(base: CGFloat) -> CGFloat {
        let base = max(Self.minimo, base)
        return switch self {
        case .estandar: base
        case .amplio: base + (base >= 16 ? 2 : 1)
        case .grande: base + (base >= 16 ? 4 : 2)
        case .muyGrande: (base * 1.3).rounded()
        // Nunca menos de la mitad más.
        case .maximo: (base * 1.5).rounded(.up)
        }
    }

    /// Lo que ha crecido la letra pequeña: 1, 1,09, 1,18, 1,27 o 1,55.
    public var escala: CGFloat { puntos(base: Self.minimo) / Self.minimo }

    public static func < (a: Self, b: Self) -> Bool { a.escala < b.escala }
}
