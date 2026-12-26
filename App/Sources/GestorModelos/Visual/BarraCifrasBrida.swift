//
//  BarraCifrasBrida.swift — barra de estadísticas con cifras que nunca se parten.
//
//  Elige la disposición por ancho con ViewThatFits: primero una fila, luego una
//  rejilla de 2 columnas y, si tampoco cabe, una lista vertical etiqueta–valor.
//  Cada etiqueta y cada valor van enteros (lineLimit 1 + fixedSize): el texto no
//  se corta ni se reparte en caracteres sueltos. La barra de volumen es flexible
//  y tiene un ancho mínimo para que nunca se comprima a 0 pt.
//

import SwiftUI

/// Una cifra de la barra: etiqueta corta y valor ya formateado.
struct CifraBarra: Identifiable, Equatable {
    let etiqueta: String
    let valor: String
    /// Texto de ayuda al pasar el cursor; `nil` si la cifra no necesita explicación.
    var ayuda: String? = nil

    var id: String { etiqueta }
}

struct BarraCifrasBrida: View {
    let cifras: [CifraBarra]
    /// Llenado de la barra de volumen (0…1); `nil` oculta la barra.
    var fraccion: Double? = nil
    var tinte: Color = Estilo.acento

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ViewThatFits(in: .horizontal) {
                FilaCifras(cifras: cifras, fraccion: fraccion, tinte: tinte)
                RejillaCifras(cifras: cifras, fraccion: fraccion, tinte: tinte)
                ListaCifras(cifras: cifras, fraccion: fraccion, tinte: tinte)
            }
        }
    }
}

/// Disposición 1: todas las cifras en una línea y la barra al final, flexible.
struct FilaCifras: View {
    let cifras: [CifraBarra]
    let fraccion: Double?
    let tinte: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            ForEach(Array(cifras.enumerated()), id: \.element.id) { indice, cifra in
                if indice > 0 { ReglaBrida(vertical: true).frame(height: 16) }
                CeldaCifraEnLinea(cifra: cifra)
            }
            if let fraccion {
                BarraVolumen(fraccion: fraccion, tinte: tinte)
                    .frame(minWidth: 80, idealWidth: 120, maxWidth: .infinity)
            }
        }
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Disposición 2: rejilla de 2 columnas; la barra ocupa el ancho bajo las cifras.
struct RejillaCifras: View {
    let cifras: [CifraBarra]
    let fraccion: Double?
    let tinte: Color

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Grid(alignment: .leading, horizontalSpacing: Estilo.espacioSeccion,
                 verticalSpacing: Estilo.espacioControl) {
                ForEach(Array(stride(from: 0, to: cifras.count, by: 2)), id: \.self) { inicio in
                    GridRow {
                        CeldaCifraEnLinea(cifra: cifras[inicio])
                        if inicio + 1 < cifras.count {
                            CeldaCifraEnLinea(cifra: cifras[inicio + 1])
                        } else {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        }
                    }
                }
            }
            .fixedSize()
            if let fraccion {
                BarraVolumen(fraccion: fraccion, tinte: tinte)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Disposición 3: una cifra por línea, etiqueta a la izquierda y valor a la derecha.
struct ListaCifras: View {
    let cifras: [CifraBarra]
    let fraccion: Double?
    let tinte: Color

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            ForEach(cifras) { cifra in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(cifra.etiqueta).fixedSize()
                    Spacer(minLength: Estilo.espacioControl)
                    Text(cifra.valor)
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        .monospacedDigit().lineLimit(1).fixedSize()
                }
                .tooltipBrida(cifra.ayuda)
            }
            if let fraccion {
                BarraVolumen(fraccion: fraccion, tinte: tinte)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Etiqueta y valor en una línea. El conjunto no se comprime: ViewThatFits cambia de disposición.
private struct CeldaCifraEnLinea: View {
    let cifra: CifraBarra

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            EtiquetaBrida(cifra.etiqueta).fixedSize()
            Text(cifra.valor)
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                .monospacedDigit().lineLimit(1).fixedSize()
        }
        .tooltipBrida(cifra.ayuda)
    }
}

private struct BarraVolumen: View {
    let fraccion: Double
    let tinte: Color

    var body: some View {
        BarraCapacidad(fraccion: fraccion, tinte: tinte, altura: 4)
            .frame(minWidth: 80, idealWidth: 120, maxWidth: .infinity)
            .accessibilityHidden(true)
    }
}
