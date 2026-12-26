//
//  LlenaElHueco.swift — ocupa el sitio que le dan sin preguntar a lo que lleva dentro
//
//  AppKit pregunta el tamaño mínimo de la ventana cada vez que cambia algo, y un campo de texto lo cambia con cada
//  tecla. `frame(maxWidth:maxHeight:)` traslada esa pregunta, y la de las guías de alineación, a todo su contenido: se
//  medía la sección entera, con todas las variantes de su cabecera, para una respuesta que ya se sabe.
//

import SwiftUI

private struct LlenaElHueco: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for hija in subviews {
            hija.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }

    func explicitAlignment(of guia: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

    func explicitAlignment(of guia: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

extension View {
    /// Todo el sitio disponible, con el contenido arriba a la izquierda. El tamaño no depende de lo que haya dentro.
    func llenaElHueco() -> some View {
        LlenaElHueco { self }
    }
}
