//
//  AnclaFocoInicial.swift — una ventana se abre sin aro en ningún control
//

import AppKit
import SwiftUI

public extension View {
    /// Con la navegación por teclado del sistema activa, macOS enfoca el primer botón al abrir la ventana y su aro
    /// se queda encendido aunque se use el ratón. Aquí el foco inicial es de una vista que no se ve: el primer Tab
    /// entra en los controles y nunca vuelve a ella. Quien pide el foco al aparecer lo sigue recibiendo.
    func sinFocoInicialEnControles() -> some View {
        background(AnclaFocoInicial().accessibilityHidden(true))
    }
}

private struct AnclaFocoInicial: NSViewRepresentable {
    func makeNSView(context: Context) -> Vista { Vista() }
    func updateNSView(_ nsView: Vista, context: Context) {}

    final class Vista: NSView {
        private var alMostrarse: NSKeyValueObservation?

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            alMostrarse = nil
            guard let window else { return }
            guard !window.isVisible else {
                // La ventana ya eligió su primer botón: SwiftUI monta esta vista después de mostrarla.
                window.makeFirstResponder(self)
                return
            }
            window.initialFirstResponder = self
            // Con un foco inicial propio, AppKit no calcula el recorrido de Tab al mostrar la ventana.
            alMostrarse = window.observe(\.isVisible) { [weak self] ventana, _ in
                MainActor.assumeIsolated {
                    guard ventana.isVisible else { return }
                    ventana.recalculateKeyViewLoop()
                    self?.alMostrarse = nil
                }
            }
        }
    }
}
