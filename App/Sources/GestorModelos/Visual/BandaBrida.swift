//
//  BandaBrida.swift — un aviso que ocupa una línea, sin partir la ventana
//
//  Un borrador por recuperar, una versión nueva, el modo seguro: va en la caja del estilo, con su margen. Pintado de lado
//  a lado con el color de las superficies era una losa pegada a la barra lateral que cortaba el cristal y el dibujo.
//

import SwiftUI

extension View {
    /// Caja de aviso con su aire alrededor. `margen`: lo que la separa de los lados; cero si ya va dentro de uno.
    func bandaBrida(margen: CGFloat = Estilo.espacioMargen) -> some View {
        padding(.horizontal, Estilo.espacioTarjeta)
            .padding(.vertical, Estilo.espacioControl + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cajaBrida()
            .padding(.horizontal, margen)
            .padding(.bottom, Estilo.espacioGrupo)
    }

    /// La misma banda por encima de la barra lateral y de la sección, alineada con ellas.
    func bandaDeVentana() -> some View {
        bandaBrida(margen: Estilo.huecoBarraFlotante).padding(.top, Estilo.espacioMicro)
    }
}
