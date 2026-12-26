//
//  ElementoAvisoBarra.swift — un aviso con palabras en la barra de menús
//
//  Un punto de color y un texto corto, junto al icono de Brida. No pide ningún permiso ni tapa nada.
//

import AppKit

@MainActor
final class ElementoAvisoBarra: NSObject {
    var alPulsar: (() -> Void)?
    private var elemento: NSStatusItem?

    func poner(_ texto: String, color: NSColor, ayuda: String, voz: String) {
        let elemento = elemento ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.elemento = elemento
        guard let boton = elemento.button else { return }
        let fuente = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let titulo = NSMutableAttributedString(string: "● ", attributes: [.font: fuente, .foregroundColor: color])
        titulo.append(NSAttributedString(string: texto, attributes: [.font: fuente]))
        boton.attributedTitle = titulo
        boton.toolTip = ayuda
        boton.setAccessibilityLabel(voz)
        boton.target = self
        boton.action = #selector(pulsado)
    }

    func quitar() {
        if let elemento { NSStatusBar.system.removeStatusItem(elemento) }
        elemento = nil
    }

    @objc private func pulsado() { alPulsar?() }
}
