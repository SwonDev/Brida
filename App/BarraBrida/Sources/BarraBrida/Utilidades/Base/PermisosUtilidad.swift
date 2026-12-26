//
//  PermisosUtilidad.swift — los permisos de macOS que pide una utilidad
//
//  Mirar cómo está un permiso nunca abre un aviso del sistema. Pedirlo, solo desde el botón de una persona.
//

import AppKit
import ApplicationServices
import CoreGraphics
import GestorModelosCore

public enum PermisoUtilidad: String, Sendable {
    case pegarDesdeOtras = "pegar"
    case accesibilidad
    /// macOS no deja preguntar si está dado: solo se sabe porque llega sonido.
    case audioSistema = "audio"
    /// macOS no lo pregunta nunca: solo se da en Ajustes.
    case discoEntero = "disco-entero"
    case grabacionPantalla = "grabacion-pantalla"

    var nombre: String { TextosUtilidades.t("utilidades.permiso.\(self == .accesibilidad ? variante : rawValue)") }

    /// La clave de sus textos: macOS 27.3 cambió el nombre de uno y la manera de dar los dos.
    var variante: String {
        [.accesibilidad, .discoEntero].contains(self) && PermisosMacOS.separados() ? "\(rawValue)-27-3" : rawValue
    }

    /// Su apartado en Ajustes del Sistema › Privacidad y seguridad.
    var ajustes: URL? {
        let panel = switch self {
        case .pegarDesdeOtras: "Privacy_Pasteboard"
        case .accesibilidad: "Privacy_Accessibility"
        case .audioSistema: "Privacy_AudioCapture"
        case .discoEntero: "Privacy_AllFiles"
        case .grabacionPantalla: "Privacy_ScreenCapture"
        }
        return PermisosMacOS.ajustes(panel)
    }
}

public enum EstadoPermisoUtilidad: Sendable, Equatable {
    case concedido
    /// macOS aún no lo ha preguntado.
    case sinPedir
    /// Se ha preguntado y no basta: hay que ir a Ajustes.
    case falta
}

@MainActor
public protocol ServicioPermisosUtilidad: AnyObject {
    func estado(_ permiso: PermisoUtilidad) -> EstadoPermisoUtilidad
    /// Hace que macOS lo pregunte o, si ya lo hizo, abre su apartado de Ajustes.
    func pedir(_ permiso: PermisoUtilidad)
    /// Lleva a donde se da uno que macOS ya ha preguntado.
    func irAAjustes(_ permiso: PermisoUtilidad)
}

@MainActor
public final class PermisosUtilidadSistema: ServicioPermisosUtilidad {
    public init() {}

    public func estado(_ permiso: PermisoUtilidad) -> EstadoPermisoUtilidad {
        switch permiso {
        case .pegarDesdeOtras: Self.estado(NSPasteboard.general.accessBehavior)
        case .accesibilidad: AXIsProcessTrusted() ? .concedido : .falta
        case .audioSistema: .sinPedir
        case .discoEntero: Self.discoEntero() ? .concedido : .falta
        case .grabacionPantalla: Self.estado(grabacion: CGPreflightScreenCaptureAccess())
        }
    }

    /// Solo «Permitir» vale: con «Preguntar», macOS avisaría en cada copia.
    nonisolated static func estado(_ acceso: NSPasteboard.AccessBehavior) -> EstadoPermisoUtilidad {
        switch acceso {
        case .alwaysAllow: .concedido
        case .default: .sinPedir
        case .ask, .alwaysDeny: .falta
        @unknown default: .falta
        }
    }

    /// macOS no dice si aún no lo ha preguntado o si ya se dijo que no: en ambos casos falta darlo en Ajustes.
    nonisolated static func estado(grabacion concedido: Bool) -> EstadoPermisoUtilidad {
        concedido ? .concedido : .falta
    }

    public func pedir(_ permiso: PermisoUtilidad) {
        switch permiso {
        case .pegarDesdeOtras:
            guard estado(permiso) == .sinPedir else { return abrirAjustes(permiso) }
            // La primera lectura hace que macOS pregunte y ponga a Brida en Ajustes. Lo leído no se usa. Fuera del hilo
            // principal: la lectura espera a que alguien conteste.
            Task { [weak self] in
                await Task.detached { _ = NSPasteboard.general.string(forType: .string) }.value
                if self?.estado(permiso) == .falta { self?.abrirAjustes(permiso) }
            }
        case .accesibilidad:
            // El aviso de macOS ya lleva a Ajustes. La clave es la de `kAXTrustedCheckOptionPrompt`, que es una variable global
            // de C y no se puede leer desde aquí sin avisos de concurrencia.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .audioSistema:
            // Lo pregunta macOS al montar la primera mezcla. Aquí solo se llega cuando ya se contestó que no.
            abrirAjustes(permiso)
        case .discoEntero:
            abrirAjustes(permiso)
        case .grabacionPantalla:
            // macOS lo pregunta una sola vez; después no hace nada y hay que ir a Ajustes.
            _ = CGRequestScreenCaptureAccess()
        }
    }

    public func irAAjustes(_ permiso: PermisoUtilidad) {
        // El aviso de Accesibilidad sale siempre y ya lleva a Ajustes. Pedir la grabación apunta a Brida en su lista.
        pedir(permiso)
        if permiso == .grabacionPantalla { abrirAjustes(permiso) }
    }

    /// Solo con ese permiso se puede abrir la lista de permisos de la cuenta. Intentarlo no hace salir ningún aviso y apunta a
    /// Brida en Ajustes, donde se da.
    private static func discoEntero() -> Bool {
        let archivo = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if archivo >= 0 { close(archivo) }
        return archivo >= 0
    }

    private func abrirAjustes(_ permiso: PermisoUtilidad) {
        if let url = permiso.ajustes { NSWorkspace.shared.open(url) }
    }
}
