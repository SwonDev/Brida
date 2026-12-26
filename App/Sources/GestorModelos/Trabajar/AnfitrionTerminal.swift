//
//  AnfitrionTerminal.swift — el sitio de la pantalla donde se pone el terminal de una sesión
//
//  El terminal es de la sesión: aquí solo se coloca y se suelta. También enseña que tiene el teclado y da la salida que
//  ningún programa puede quitar: ⌃Tab. Tab, Esc y lo demás son del programa.
//

import AppKit
import SwiftUI

struct AnfitrionTerminal: NSViewRepresentable {
    let superficie: any SuperficieTerminal
    /// Las esquinas del estilo, en puntos.
    var redondeo: CGFloat = 0
    @Binding var conTeclado: Bool

    /// Al salir en pantalla se queda con el teclado: es donde la persona va a escribir.
    func makeNSView(context: Context) -> CajaTerminal {
        let caja = CajaTerminal()
        caja.alSalirEnPantalla = { [superficie] in superficie.enfocar() }
        return caja
    }

    func updateNSView(_ caja: CajaTerminal, context: Context) {
        let enlace = $conTeclado
        caja.alCambiarTeclado = { if enlace.wrappedValue != $0 { enlace.wrappedValue = $0 } }
        caja.poner(superficie.vista)
        caja.redondear(redondeo)
        superficie.vestir()
    }

    static func dismantleNSView(_ caja: CajaTerminal, coordinator: ()) { caja.soltar() }
}

final class CajaTerminal: NSView {
    var alCambiarTeclado: (Bool) -> Void = { _ in }
    /// Una sola vez, cuando ya tiene ventana. Antes no se le puede dar el teclado.
    var alSalirEnPantalla: (() -> Void)?
    private weak var terminal: NSView?
    private var observacion: NSKeyValueObservation?

    func poner(_ vista: NSView) {
        guard terminal !== vista || vista.superview !== self else { return }
        soltar()
        terminal = vista
        vista.frame = bounds
        vista.autoresizingMask = [.width, .height]
        addSubview(vista)
    }

    /// Lo hace la capa, que no cuesta al dibujar; un recorte de SwiftUI compondría aparte cada fotograma.
    func redondear(_ radio: CGFloat) {
        wantsLayer = true
        layer?.cornerRadius = radio
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = radio > 0
    }

    /// Otra pantalla puede haberse quedado ya con él: solo se quita si sigue aquí.
    func soltar() {
        if terminal?.superview === self { terminal?.removeFromSuperview() }
        terminal = nil
    }

    var tieneElTeclado: Bool {
        guard let terminal, let primero = window?.firstResponder as? NSView else { return false }
        return primero.isDescendant(of: terminal)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observacion = window?.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.avisar() }
        }
        guard window != nil, let alSalir = alSalirEnPantalla else { return }
        alSalirEnPantalla = nil
        DispatchQueue.main.async(execute: alSalir)
    }

    private func avisar() {
        // El foco puede cambiar mientras SwiftUI actualiza las vistas.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            alCambiarTeclado(tieneElTeclado)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modificadores = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.keyCode == 48, tieneElTeclado, modificadores.subtracting(.shift) == .control else {
            return super.performKeyEquivalent(with: event)
        }
        if modificadores.contains(.shift) { window?.selectPreviousKeyView(nil) } else { window?.selectNextKeyView(nil) }
        // Si no hay otro control al que ir, o es del propio terminal, el teclado sale igualmente y Tab empieza por el principio.
        if tieneElTeclado { window?.makeFirstResponder(nil) }
        return true
    }
}
