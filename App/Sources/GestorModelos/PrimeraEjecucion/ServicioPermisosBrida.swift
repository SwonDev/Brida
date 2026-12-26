//
//  ServicioPermisosBrida.swift: lectura y solicitud de los cuatro permisos
//
//  Leer nunca abre un diálogo del sistema. Pedir se ejecuta solo desde el botón
//  de una persona; el servicio no guarda credenciales ni envía datos fuera del Mac.
//

import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation

@MainActor
protocol ServicioPermisosBrida: Sendable {
    func estado(_ permiso: PermisoBrida) async -> EstadoPermisoBrida
    func pedir(_ permiso: PermisoBrida) async -> EstadoPermisoBrida
}

/// Implementación real. Cada permiso consulta la API del sistema que ya existe
/// en el Mac; no añade ninguna dependencia ni descarga nada.
@MainActor
struct ServicioPermisosSistema: ServicioPermisosBrida {
    init() {}

    func estado(_ permiso: PermisoBrida) async -> EstadoPermisoBrida {
        switch permiso {
        case .microfono:
            return Self.estadoMicrofono(AVCaptureDevice.authorizationStatus(for: .audio))
        case .accesibilidad:
            return Self.estadoAccesibilidad()
        case .grabacion:
            return Self.estadoGrabacion()
        case .avisos:
            return Self.estadoAvisos(await NotificacionesBrida.compartidas.leerEstadoPermiso())
        }
    }

    func pedir(_ permiso: PermisoBrida) async -> EstadoPermisoBrida {
        switch permiso {
        case .microfono:
            let concedido = await AVCaptureDevice.requestAccess(for: .audio)
            return concedido ? .concedido : .denegado
        case .accesibilidad:
            // El sistema abre el panel de Accesibilidad; el cambio se confirma
            // allí y el estado se vuelve a leer al pulsar «Revisar».
            // La clave documentada de AXUIElement.h; se escribe literal para no
            // tocar la variable global C desde un contexto concurrente.
            let opciones = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opciones)
            return AXIsProcessTrusted() ? .concedido : .noSolicitado
        case .grabacion:
            if CGPreflightScreenCaptureAccess() { return .concedido }
            _ = CGRequestScreenCaptureAccess()
            return CGPreflightScreenCaptureAccess() ? .concedido : .noSolicitado
        case .avisos:
            let concedido = await NotificacionesBrida.compartidas.pedirPermiso()
            return concedido ? .concedido : .denegado
        }
    }

    /// Consultas sin diálogo, separadas para poder probar su traducción.
    static func estadoAccesibilidad() -> EstadoPermisoBrida {
        AXIsProcessTrusted() ? .concedido : .noSolicitado
    }

    static func estadoGrabacion() -> EstadoPermisoBrida {
        CGPreflightScreenCaptureAccess() ? .concedido : .noSolicitado
    }

    static func estadoMicrofono(_ estado: AVAuthorizationStatus) -> EstadoPermisoBrida {        switch estado {
        case .authorized: .concedido
        case .denied, .restricted: .denegado
        case .notDetermined: .noSolicitado
        @unknown default: .desconocido
        }
    }

    static func estadoAvisos(_ estado: EstadoPermisoAvisos) -> EstadoPermisoBrida {
        switch estado {
        case .permitido: .concedido
        case .denegado: .denegado
        case .sinDecidir: .noSolicitado
        case .comprobando, .desconocido: .desconocido
        }
    }
}
