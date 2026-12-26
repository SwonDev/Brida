//
//  PieFijoBrida.swift — lo que se queda fijo al pie mientras lo de arriba se desplaza
//
//  El pie ocupa su propio sitio: el contenido acaba donde empieza él y nunca pasa por debajo. Con `safeAreaInset` sí
//  pasaba, y una superficie con cristal dejaba leer los dos textos a la vez. Como no tapa nada, tampoco necesita un
//  plano detrás: va sobre el mismo lienzo que la sección, y solo sus campos y botones llevan superficie.
//

import SwiftUI

extension View {
    /// Pone `pie` fijo debajo de este contenido, que se queda con el alto que sobre.
    func pieFijo(@ViewBuilder _ pie: () -> some View) -> some View {
        VStack(spacing: 0) {
            frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            pie()
        }
    }
}
