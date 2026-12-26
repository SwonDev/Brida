//
//  DireccionVisual.swift — rasgos compartidos del lenguaje OpenCode de Brida
//

import SwiftUI

enum DireccionVisual: String, Sendable {
    case opencode = "OpenCode"

    var etiqueta: String { TextosZona02d.t("direccion.brida-lenguaje-opencode") }
}

/// Rasgos compartidos por la composición elegida. Radio y título de bloque
/// viven aquí para que todas las tarjetas guarden el mismo ritmo.
enum TemaVisual {
    /// Esquinas rectas en todo; solo los puntos de estado son redondos.
    static let radioGrande: CGFloat = 0
    static let radioMediano: CGFloat = 0

    static func tituloBloque(_ texto: String, detalle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(texto)
                .font(Estilo.mono(13))
                .foregroundStyle(Estilo.texto)
                .accessibilityHidden(true)
            if let detalle {
                Text(detalle)
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(detalle.map { TextosZona02d.t("banda.texto", "\(texto)", "\($0)") } ?? texto)
    }
}
