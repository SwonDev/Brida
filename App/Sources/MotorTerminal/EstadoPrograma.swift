//
//  EstadoPrograma.swift — lo que un programa del terminal dice que está haciendo (OSC 7501): OMP lo cuenta en cada turno
//

extension SesionTerminal {
    /// Para quien ya tenga otro `EstadoPrograma`.
    public typealias Estado = EstadoPrograma
}

/// El estado más urgente de los que cuenta el programa. La frase es suya: texto para enseñar, nunca una orden.
public struct EstadoPrograma: Sendable, Equatable {
    public enum Fase: Sendable, Equatable {
        case quieto
        case trabajando
        /// No puede seguir hasta que la persona haga algo; dice qué, si lo sabe.
        case espera(Motivo?)
        /// Ha acabado un encargo.
        case terminado
        case fallo
    }

    public enum Motivo: String, Sendable {
        case permiso, pregunta, cuenta
    }

    public let fase: Fase
    /// De 0 a 100, si lo dice.
    public let progreso: Int?
    public let frase: String?

    /// Tiene algo a medias: trabaja o espera una respuesta.
    public var aMedias: Bool {
        switch fase {
        case .trabajando, .espera: true
        case .quieto, .terminado, .fallo: false
        }
    }

    /// Lo que manda el motor: «estado novedad motivo progreso frase».
    static func leer(_ texto: String) -> (estado: EstadoPrograma, novedad: Bool)? {
        let partes = texto.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard partes.count == 5 else { return nil }
        let fase: Fase
        switch partes[0] {
        case "quieto": fase = .quieto
        case "trabajando": fase = .trabajando
        case "espera": fase = .espera(Motivo(rawValue: partes[2]))
        case "terminado": fase = .terminado
        case "fallo": fase = .fallo
        default: return nil
        }
        return (EstadoPrograma(fase: fase, progreso: Int(partes[3]), frase: partes[4].isEmpty ? nil : partes[4]), partes[1] == "1")
    }
}
