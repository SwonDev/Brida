//
//  TamanoDurantePrueba.swift — lo que se está mirando no se mueve mientras Brida se prueba otro estilo
//
//  Cada estilo trae su letra, su aire y su margen. Si la galería se midiera con el que se prueba, la muestra se apartaría
//  del puntero, entraría la de al lado y la ventana saltaría de un estilo al otro sin parar. Aquí cada pieza conserva la
//  medida que tenía con el estilo elegido hasta que se deja de probar.
//

import SwiftUI

extension View {
    /// Mide lo mismo mientras se prueba un estilo que justo antes de probarlo.
    func quietaDurantePrueba() -> some View {
        TamanoDurantePrueba(probando: TemaActivo.compartido.enPrueba != nil) { self }
    }
}

struct TamanoDurantePrueba: Layout {
    let probando: Bool

    struct Medidas { var hechas: [Propuesta: CGSize] = [:] }

    struct Propuesta: Hashable {
        let ancho: CGFloat?, alto: CGFloat?
        init(_ p: ProposedViewSize) { (ancho, alto) = (p.width, p.height) }
    }

    func makeCache(subviews: Subviews) -> Medidas { Medidas() }

    /// Al cambiar de estilo cambian las subvistas: las medidas de antes son justo las que hay que conservar.
    func updateCache(_ cache: inout Medidas, subviews: Subviews) { if !probando { cache = Medidas() } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Medidas) -> CGSize {
        let clave = Propuesta(proposal)
        if probando, let medida = cache.hechas[clave] { return medida }
        let medida = subviews.first?.sizeThatFits(proposal) ?? .zero
        if !probando { cache.hechas[clave] = medida }
        return medida
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Medidas) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}
