//
//  PlanoDeFicha.swift — la ficha que se abre junto a la lista, o en su lugar
//
//  En los estilos de esquinas redondas es una pieza suelta, con su hueco alrededor, como la barra lateral: pegada a los
//  bordes era una losa que cortaba el cristal en seco. En los de cajas rectas sigue siendo una columna con su regla.
//

import GestorModelosCore
import SwiftUI

enum SitioDeFicha {
    /// Columna a la derecha de la lista.
    case alLado
    /// Ocupa el sitio de la lista.
    case entera
}

extension View {
    func planoDeFicha(_ sitio: SitioDeFicha) -> some View { modifier(PlanoDeFicha(sitio: sitio)) }
}

private struct PlanoDeFicha: ViewModifier {
    let sitio: SitioDeFicha

    /// Con menos radio que esto, el hueco alrededor se vería como un descuido.
    private static let radioMinimo = 8.0

    func body(content: Content) -> some View {
        if Estilo.ficha.forma.radioPanel >= Self.radioMinimo {
            content
                .clipShape(Estilo.forma(.panel))
                .cajaBrida()
                .padding([.horizontal, .bottom], Estilo.huecoBarraFlotante)
        } else {
            content
                .background(Estilo.superficie)
                .overlay(alignment: .leading) {
                    if sitio == .alLado { ReglaBrida(vertical: true, color: Estilo.lineaFuerte) }
                }
        }
    }
}
