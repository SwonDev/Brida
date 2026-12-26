//
//  FlechaAbrir.swift — acción secundaria al hover/foco en HF
//
//  Una flecha pixel pequeña dice «abrir» cuando el puntero está encima o
//  la fila tiene el foco de teclado. No crea una acción nueva: la fila
//  completa sigue siendo el botón. Sin hover/foco no hay dibujo ni bucle.
//  El trazo sale del catálogo (`IconoBrida.abrirDetalle`, `corner-up-right`
//  oficial): aquí solo queda el fundido, nunca un dibujo propio.
//

import GestorModelosCore
import SwiftUI

struct FlechaAbrir: View {
    let visible: Bool

    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        IconoPixel(.abrirDetalle)
            .foregroundStyle(Estilo.iconoTerciario)
            .opacity(visible ? 1 : 0)
            .animation(reducir ? nil : MovimientoBrida.fundido(.rapido, reducir: reducir), value: visible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
