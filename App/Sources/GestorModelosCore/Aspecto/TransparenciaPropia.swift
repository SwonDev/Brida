//
//  TransparenciaPropia.swift — la excepción de Brida a «Reducir transparencia», y el material de detrás
//
//  De fábrica Brida obedece a macOS y se pinta opaca. Quien quiera el cristal solo en Brida lo pide en Ajustes:
//  entonces este proceso, y ningún otro, deja de ver ese ajuste. No se escribe nada en las preferencias del
//  sistema: es el dominio de argumentos, que vive en memoria y muere con el proceso. AppKit lee ese ajuste una
//  sola vez, así que la elección vale desde el siguiente arranque.
//

import AppKit
import SwiftUI

@MainActor
public enum TransparenciaPropia {
    private static let clave = "reduceTransparency"

    /// Lo que pide macOS, sin la excepción de Brida: se lee de la persona, saltándose el dominio de argumentos.
    public static var macOSReduce: Bool {
        CFPreferencesCopyValue(clave as CFString, "com.apple.universalaccess" as CFString,
                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool ?? false
    }

    /// Si este proceso tiene que pintar sin transparencia.
    public static var reducida: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }

    /// La elección de la persona todavía no es lo que se ve: hace falta volver a abrir Brida.
    public static func pendiente(siempre: Bool) -> Bool {
        pendiente(siempre: siempre, macOSReduce: macOSReduce, reducida: reducida)
    }

    nonisolated static func pendiente(siempre: Bool, macOSReduce: Bool, reducida: Bool) -> Bool {
        macOSReduce && reducida == siempre
    }

    /// Aplica la elección de la persona. Se llama antes de crear ventanas y al cambiar el ajuste.
    public static func aplicar(siempre: Bool) {
        let defaults = UserDefaults.standard
        var argumentos = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        guard (argumentos[clave] as? Bool) != (siempre ? false : nil) else { return }
        argumentos[clave] = siempre ? false : nil
        defaults.setVolatileDomain(argumentos, forName: UserDefaults.argumentDomain)
    }
}

/// Material de macOS que difumina lo que hay detrás de la ventana.
public struct MaterialDetras: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let vista = NSVisualEffectView()
        vista.material = .fullScreenUI
        vista.blendingMode = .behindWindow
        // Activo siempre: si dependiera del foco, la ventana cambiaría de color al pasar a otra app.
        vista.state = .active
        return vista
    }

    public func updateNSView(_ vista: NSVisualEffectView, context: Context) {}
}
