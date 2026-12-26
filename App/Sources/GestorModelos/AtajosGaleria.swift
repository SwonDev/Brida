//
//  AtajosGaleria.swift — atajos de galería
//
//  Regla única: los atajos solo actúan cuando el foco NO está en un campo de
//  texto. Se comprueba con el respondiente de NSApp, sin tocar atajos del
//  sistema. La acción es inyectable para poder probarla sin abrir ventanas
//  ni lanzar backend.
//

import AppKit
import SwiftUI

/// Intención derivada de un atajo de galería. Nada se ejecuta hasta que el
/// foco no esté en un campo de texto.
enum IntencionAtajoGaleria: Hashable, Sendable {
    case abrirFicha
    case planificar
    case copiar
    case filtrar
    case mover(direccion: Int)
    case verMuestra
    case cancelar
}

/// Responde a los atajos de una galería. Puro salvo la lectura del foco, que
/// se aísla aquí para que las pruebas puedan inyectar `focoEnTexto`.
@MainActor
final class AtajosGaleria {
    var focoEnTexto: () -> Bool = {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }

    private let ejecutar: (IntencionAtajoGaleria) -> Void

    init(ejecutar: @escaping (IntencionAtajoGaleria) -> Void) {
        self.ejecutar = ejecutar
    }

    /// Devuelve `true` cuando el atajo se ha consumido.
    @discardableResult
    func atajo(_ intencion: IntencionAtajoGaleria) -> Bool {
        guard !focoEnTexto() else { return false }
        ejecutar(intencion)
        return true
    }
}
