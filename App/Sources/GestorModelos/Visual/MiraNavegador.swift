//
//  MiraNavegador.swift — marca que acompaña al puntero en el margen de la barra lateral
//
//  Implementación propia, escrita desde la descripción de DESIGN.md («Mira de la navegación»).
//

import GestorModelosCore
import SwiftUI

/// Dónde se dibuja la marca. Puro, para comprobar que nunca invade el texto de las filas.
nonisolated enum CursorNavegador {
    static let ancho: CGFloat = 3
    /// Alto de la marca cuando el puntero está entre filas.
    static let altoSuelto: CGFloat = 12
    static let opacidadSuelto = 0.45
    /// El puntero se sigue a saltos de este lado: los movimientos menores no repintan nada.
    static let salto: CGFloat = 4

    static func escalon(_ y: CGFloat) -> CGFloat { (y / salto).rounded() * salto }

    /// Marco dentro de la barra: el alto de la fila señalada o, entre filas, una marca corta
    /// a la altura del puntero. Centrado en el margen y sin salirse de la parte visible.
    static func marco(puntero: CGFloat, fila: ClosedRange<CGFloat>?, margen: CGFloat, alto: CGFloat) -> CGRect {
        let tramo = fila ?? (puntero - altoSuelto / 2)...(puntero + altoSuelto / 2)
        let arriba = min(max(tramo.lowerBound, 0), alto)
        let abajo = min(max(tramo.upperBound, arriba), alto)
        let grueso = min(ancho, margen)
        return CGRect(x: (margen - grueso) / 2, y: arriba, width: grueso, height: abajo - arriba)
    }
}

private struct ClaveFilaSenalada: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// La fila bajo el puntero le dice a la marca hasta dónde estirarse.
    func senaladaPorMira(_ encima: Bool) -> some View {
        anchorPreference(key: ClaveFilaSenalada.self, value: .bounds) { encima ? $0 : nil }
    }
}

struct MiraNavegador: ViewModifier {
    /// Margen libre a la izquierda de las filas, donde vive la marca.
    let margen: CGFloat
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(\.reducirMovimientoBrida) private var reducir
    @State private var puntero: CGFloat?

    private var activa: Bool { preferencias.miraNavegacion && !reducir }

    func body(content: Content) -> some View {
        content
            .onContinuousHover { fase in
                switch fase {
                case .active(let punto) where activa:
                    let escalon = CursorNavegador.escalon(punto.y)
                    if puntero != escalon { puntero = escalon }
                case .active, .ended:
                    if puntero != nil { puntero = nil }
                }
            }
            .backgroundPreferenceValue(ClaveFilaSenalada.self) { fila in
                GeometryReader { espacio in
                    marca(fila: fila.map { espacio[$0] }, alto: espacio.size.height)
                }
                .animation(MovimientoBrida.fundido(.salida, reducir: false), value: puntero == nil)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    @ViewBuilder
    private func marca(fila: CGRect?, alto: CGFloat) -> some View {
        if activa, let puntero {
            let marco = CursorNavegador.marco(
                puntero: puntero, fila: fila.map { $0.minY...$0.maxY }, margen: margen, alto: alto)
            Rectangle()
                .fill(Estilo.acento)
                .opacity(fila == nil ? CursorNavegador.opacidadSuelto : 1)
                .frame(width: marco.width, height: marco.height)
                .offset(x: marco.minX, y: marco.minY)
                .animation(MovimientoBrida.movimiento(.rapido, reducir: false), value: marco)
                .transition(.opacity)
        }
    }
}
