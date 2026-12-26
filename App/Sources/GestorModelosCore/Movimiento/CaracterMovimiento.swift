//
//  CaracterMovimiento.swift — cómo se mueve cada tema, dentro de los límites de Brida
//
//  Un tema elige un carácter; el carácter elige la curva, el ritmo y el recorrido. Los límites no se
//  eligen: por debajo de 300 ms, sin rebote y siempre interrumpible desde donde esté.
//

import SwiftUI

public enum CaracterMovimiento: String, CaseIterable, Sendable {
    /// El de Brida de siempre: muelle sin rebote.
    case sereno
    /// Arranca rápido y se asienta despacio, como el cristal.
    case fluido
    /// Corto y casi lineal.
    case seco
    /// Arranque firme y parada exacta.
    case mecanico
    /// Una hoja que se posa.
    case papel
    /// El más suave.
    case organico
    /// A pasos, como un juego de 8 bits.
    case pixel

    /// Nada en la interfaz dura más.
    public static let maximo = 0.29

    /// Cuánto se estira o se acorta cada duración de `TiemposMovimiento`.
    public var ritmo: Double {
        switch self {
        case .sereno, .mecanico, .pixel: 1
        case .fluido, .organico: 1.03
        case .papel: 0.95
        case .seco: 0.7
        }
    }

    /// Puntos que recorre algo al entrar.
    public var recorrido: CGFloat {
        switch self {
        case .sereno: 6
        case .fluido: 8
        case .seco: 3
        case .mecanico: 6
        case .papel: 10
        case .organico: 7
        case .pixel: 8
        }
    }

    /// Escala de lo que se está pulsando.
    public var escalaPulsacion: CGFloat {
        switch self {
        case .sereno, .papel, .mecanico: 0.98
        case .fluido, .organico: 0.975
        case .seco, .pixel: 0.985
        }
    }

    /// Fotogramas de `pixel`; los demás son continuos.
    public static let pasosPixel = 5

    public func duracion(_ base: Double) -> Double { min(base * ritmo, Self.maximo) }

    /// La curva de este carácter para una duración base.
    public func animacion(_ base: Double) -> Animation {
        let segundos = duracion(base)
        switch self {
        case .sereno, .organico: return .spring(duration: segundos, bounce: 0)
        case .fluido: return .timingCurve(0.16, 1, 0.3, 1, duration: segundos)
        case .seco: return .timingCurve(0.25, 0.4, 0.6, 1, duration: segundos)
        case .mecanico: return .timingCurve(0.3, 0, 0.1, 1, duration: segundos)
        case .papel: return .timingCurve(0.2, 0.8, 0.2, 1, duration: segundos)
        case .pixel: return Animation(PasosPixel(duracion: segundos, pasos: Self.pasosPixel))
        }
    }

    /// La misma curva para Core Animation. Los muelles usan su equivalente sin rebote.
    public var curvaCapas: CAMediaTimingFunction {
        switch self {
        case .sereno, .organico: CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
        case .fluido: CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        case .seco: CAMediaTimingFunction(controlPoints: 0.25, 0.4, 0.6, 1)
        case .mecanico: CAMediaTimingFunction(controlPoints: 0.3, 0, 0.1, 1)
        case .papel, .pixel: CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        }
    }
}

/// Avanza a saltos iguales; el primero llega con el primer fotograma, para que se note al instante.
struct PasosPixel: CustomAnimation {
    let duracion: Double
    let pasos: Int

    static func fraccion(_ tiempo: Double, duracion: Double, pasos: Int) -> Double {
        guard duracion > 0, pasos > 0 else { return 1 }
        return min(1, (floor(max(0, tiempo) / duracion * Double(pasos)) + 1) / Double(pasos))
    }

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time < duracion else { return nil }
        return value.scaled(by: Self.fraccion(time, duracion: duracion, pasos: pasos))
    }
}
