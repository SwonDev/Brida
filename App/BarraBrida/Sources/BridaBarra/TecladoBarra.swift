//
//  TecladoBarra.swift — pegar en la app que está delante
//
//  Manda ⌘V como si se pulsara. macOS solo lo deja con el permiso de Accesibilidad, que el portapapeles pide al activar
//  «Pegar directamente».
//

import CoreGraphics

enum TecladoBarra {
    /// La tecla V, por su sitio en el teclado.
    private static let teclaV: CGKeyCode = 9

    static func pegar() {
        let origen = CGEventSource(stateID: .combinedSessionState)
        for baja in [true, false] {
            let evento = CGEvent(keyboardEventSource: origen, virtualKey: teclaV, keyDown: baja)
            evento?.flags = .maskCommand
            evento?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }
}
