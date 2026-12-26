//
//  AltoPanelBarra.swift — el panel mide lo que su contenido, hasta donde quepa en la pantalla
//

import AppKit

@MainActor
public final class AltoPanelBarra {
    private var intentos = 0
    private static let maximoIntentos = 10

    public init() {}

    /// Mide `vista` y pasa a `aplicar` el alto del panel en una pantalla que deja libres `visible` puntos; lo que no quepa se
    /// desplaza dentro. Tras un cambio, SwiftUI no dice su tamaño hasta la vuelta siguiente: entonces se mide otra vez sin
    /// tocar el panel, que si no se encogería y volvería a crecer.
    public func ajustar(_ vista: NSView, visible: CGFloat, aplicar: @escaping @MainActor (CGFloat) -> Void) {
        let tope = visible - DisenoBarra.margenPanelPantalla
        vista.layoutSubtreeIfNeeded()
        let pedido = vista.fittingSize.height
        if pedido > 0 {
            intentos = 0
            return aplicar(min(tope, pedido.rounded(.up)))
        }
        guard intentos < Self.maximoIntentos else {
            intentos = 0
            return aplicar(min(tope, DisenoBarra.altoMaximo))   // sin medida, entero y no invisible
        }
        intentos += 1
        DispatchQueue.main.async { [weak self, weak vista] in
            guard let self, let vista else { return }
            self.ajustar(vista, visible: visible, aplicar: aplicar)
        }
    }
}
