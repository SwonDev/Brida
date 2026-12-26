//
//  CapacidadPixel.swift — celdas de RAM/disco en Inicio
//
//  Las cifras, la unidad y la procedencia siguen siendo las de la fuente
//  real; la barra solo reparte la fracción en celdas rectas. Sin valor no
//  hay barra y el texto «Sin dato» manda. Ningún barrido ni sondeo nuevo.
//

import GestorModelosCore
import SwiftUI

struct CapacidadPixel: View {
    let fraccion: Double?
    let tinte: Color

    static let celdas = 20

    private var segura: Double? {
        guard let fraccion, fraccion.isFinite else { return nil }
        return min(1, max(0, fraccion))
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<Self.celdas, id: \.self) { celda in
                Rectangle()
                    .fill(segura == nil ? Estilo.rellenoHover
                          : (celda < Int((segura! * Double(Self.celdas)).rounded(.down))
                             ? tinte : Estilo.rellenoHover))
                    // El contorno mantiene legible la proporción también en los
                    // temas oscuros donde el hueco y el fondo casi coinciden.
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.lineaFuerte.opacity(0.7), lineWidth: 0.5) }
                    .frame(height: 8)
            }
        }
        .cambioDeEstado(segura.map { Int(($0 * Double(Self.celdas)).rounded(.down)) })
        .accessibilityHidden(true)
    }
}
