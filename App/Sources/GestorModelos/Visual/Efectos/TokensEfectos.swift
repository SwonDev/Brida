//
//  TokensEfectos.swift — colores y semántica accesible de los efectos
//
//  Las seis intensidades salen de la escala neutra de DESIGN.md. El acento
//  solo se usa como señal semántica de actividad de audio y siempre acompaña
//  a texto o a una etiqueta de VoiceOver: nunca comunica por sí solo. Los
//  estados y su causa se resuelven aquí para que todas las piezas hablen
//  igual en claro, oscuro y en los seis temas.
//

import SwiftUI

/// Papel de color permitido en una pieza de catálogo. Cada caso apunta a un
/// token existente de `Estilo`; no hay colores libres ni gradientes.
enum RolColorEfecto: String, CaseIterable, Sendable {
    case relleno
    case rellenoHover
    case iconoTerciario
    case textoSecundario
    case textoCuerpo
    case textoEnfasis
    case acentoActividad

    var token: String { rawValue }

    var esAcento: Bool { self == .acentoActividad }

    var color: Color {
        switch self {
        case .relleno: Estilo.relleno
        case .rellenoHover: Estilo.rellenoHover
        case .iconoTerciario: Estilo.iconoTerciario
        case .textoSecundario: Estilo.textoSecundario
        case .textoCuerpo: Estilo.textoCuerpo
        case .textoEnfasis: Estilo.textoEnfasis
        case .acentoActividad: Estilo.acento
        }
    }
}

/// Escala de seis niveles para el modo de píxeles. Nivel 0 es la celda
/// apagada y el 5 la más intensa; el acento se reserva al nivel de actividad
/// y exige etiqueta textual.
enum EscalaNeutralEfecto {
    static let niveles: [RolColorEfecto] = [
        .relleno, .rellenoHover, .iconoTerciario,
        .textoSecundario, .textoCuerpo, .textoEnfasis
    ]

    static let actividad = RolColorEfecto.acentoActividad

    static func color(nivel: Int) -> Color {
        niveles[min(max(nivel, 0), niveles.count - 1)].color
    }
}

/// Estado y causa en texto. VoiceOver lee exactamente lo que ve la persona:
/// el color o el movimiento nunca son la única fuente de información.
struct SemanticaEfecto: Sendable, Equatable {
    let estado: String
    let causa: String?
    let actividad: Bool

    var texto: String {
        [estado, causa].compactMap { $0 }.joined(separator: " · ")
    }

    var etiquetaAccesibilidad: String { texto }
}

/// Estados genéricos del ciclo compartido. Cada efecto los concreta con sus
/// etiquetas reales, sin inventar progreso ni emociones.
enum EstadoEfectoBrida: Sendable, Equatable {
    case inactivo
    case activo(String)
    case error(String)

    var semantica: SemanticaEfecto {
        switch self {
        case .inactivo:
            SemanticaEfecto(estado: TextosZona02d.t("voicepixel.inactivo"), causa: nil, actividad: false)
        case .activo(let etiqueta):
            SemanticaEfecto(estado: etiqueta.isEmpty ? TextosZona02d.t("tokens.activo") : etiqueta,
                            causa: nil, actividad: true)
        case .error(let causa):
            SemanticaEfecto(estado: TextosZona02d.t("comun.error"), causa: causa, actividad: false)
        }
    }
}
