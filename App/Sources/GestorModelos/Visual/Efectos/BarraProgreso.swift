//
//  BarraProgreso.swift — progreso discreto de Descargas
//
//  Veinte celdas cuadradas muestran la fracción REAL del trabajo; la cifra
//  numérica sigue siendo la fuente de verdad y se lee junto a la barra. No
//  hay temporizador ni avance inventado: cada celda cambia solo cuando llega
//  un valor nuevo del backend. Sin fracción conocida no se dibuja ninguna
//  celda de progreso.
//

import SwiftUI

struct BarraProgreso: View {
    let fraccion: Double?
    let tinte: Color
    var etiqueta: String = TextosZona02d.t("progreso.progreso-de-la-descarga")

    static let celdas = 20

    private var fraccionSegura: Double? {
        guard let fraccion, fraccion.isFinite else { return nil }
        return min(1, max(0, fraccion))
    }

    private var llenas: Int {
        guard let fraccionSegura else { return 0 }
        return Int((fraccionSegura * Double(Self.celdas)).rounded(.down))
    }

    private var porcentaje: String {
        guard let fraccionSegura else { return TextosZona02d.t("comun.sin-dato") }
        return TextosZona02d.t("inicio.texto", "\(Int((fraccionSegura * 100).rounded(.down)))")
    }

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioControl) {
            HStack(spacing: 2) {
                ForEach(0..<Self.celdas, id: \.self) { celda in
                    Rectangle()
                        .fill(celda < llenas ? tinte : Estilo.rellenoHover)
                        .frame(width: 8, height: 8)
                }
            }
            // La celda que se llena se funde; nunca se llena una que el servicio no haya confirmado.
            .cambioDeEstado(llenas)
            Text(porcentaje)
                .cifraViva(porcentaje, numero: fraccionSegura)
                .font(Estilo.mono(11))
                .monospacedDigit()
                .foregroundStyle(Estilo.textoEnfasis)
                .frame(width: Estilo.escalado(38), alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(etiqueta)
        .accessibilityValue(fraccionSegura == nil ? TextosZona02d.t("comun.sin-dato") : porcentaje)
    }
}
