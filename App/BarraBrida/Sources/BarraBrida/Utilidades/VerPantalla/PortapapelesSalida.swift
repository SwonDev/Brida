//
//  PortapapelesSalida.swift — dejar lo leído o el color en el portapapeles
//
//  Se escribe como una copia nueva y solo para este Mac: así no viaja por el Portapapeles Universal y el Portapapeles de
//  Brida lo recoge si está encendido.
//

import AppKit

@MainActor
protocol SalidaPortapapeles: AnyObject {
    /// Pone el texto en el portapapeles. `false` si macOS no lo acepta.
    @discardableResult
    func copiar(_ texto: String) -> Bool
}

@MainActor
final class SalidaPortapapelesSistema: SalidaPortapapeles {
    private let tabla: NSPasteboard

    init(_ tabla: NSPasteboard = .general) {
        self.tabla = tabla
    }

    @discardableResult
    func copiar(_ texto: String) -> Bool {
        tabla.prepareForNewContents(with: .currentHostOnly)
        return tabla.setString(texto, forType: .string)
    }
}
