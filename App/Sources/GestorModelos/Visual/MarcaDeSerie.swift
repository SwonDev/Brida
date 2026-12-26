//
//  MarcaDeSerie.swift — cómo se distingue cada curva de una gráfica: por su color, por su trazo y por su marca
//

import Charts
import SwiftUI

/// La primera curva va seguida y con puntos redondos; la segunda, a rayas y con rombos. Sin ver el color se siguen igual.
struct MarcaDeSerie: Equatable {
    let indice: Int

    init(_ indice: Int) { self.indice = indice }

    var color: Color { indice == 0 ? Estilo.acento : Estilo.estadoTrabajando }
    var trazo: StrokeStyle { StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: indice == 0 ? [] : [6, 5]) }
    var simbolo: BasicChartSymbolShape { indice == 0 ? .circle : .diamond }
}

/// La muestra de la leyenda: el mismo trazo y la misma marca que en la gráfica.
struct MuestraDeSerie: View {
    let marca: MarcaDeSerie

    var body: some View {
        ZStack {
            Path { $0.move(to: CGPoint(x: 1, y: 5)); $0.addLine(to: CGPoint(x: 27, y: 5)) }
                .stroke(marca.color, style: marca.trazo)
            AnyShape(marca.simbolo).fill(marca.color).frame(width: 8, height: 8)
        }
        .frame(width: 28, height: 10)
        .accessibilityHidden(true)
    }
}
