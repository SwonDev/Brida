//
//  VigiaBridaVisible.swift — avisa cuando Brida deja de verse
//
//  Con el micrófono abierto, la persona tiene que ver que se la escucha. Si se cierra, minimiza u oculta la ventana, se bloquea o
//  apaga la pantalla, sale el salvapantallas, el Mac se va a reposo o entra otra persona, ya no se ve. Que otra app la tape no
//  cuenta: el Asistente las maneja por delante.
//

import AppKit
import GestorModelosCore

final class VigiaBridaVisible {
    private var observadores: [(NotificationCenter, any NSObjectProtocol)] = []

    init(app: NotificationCenter = .default, mac: NotificationCenter = NSWorkspace.shared.notificationCenter,
         sesion: NotificationCenter = DistributedNotificationCenter.default(),
         seVe: @escaping @MainActor (_ sinContar: NSWindow?) -> Bool = { VigiaBridaVisible.hayVentana(sinContar: $0) },
         alDejarDeVerse: @escaping @MainActor () -> Void) {
        func observa(_ centro: NotificationCenter, _ nombre: Notification.Name, _ deja: @escaping @MainActor (NSWindow?) -> Bool) {
            observadores.append((centro, centro.addObserver(forName: nombre, object: nil, queue: .main) { aviso in
                let ventana = aviso.object as? NSWindow
                MainActor.assumeIsolated { if deja(ventana) { alDejarDeVerse() } }
            }))
        }
        // Al avisar de que se cierra, la ventana aún dice que se ve.
        observa(app, NSWindow.willCloseNotification) { !seVe($0) }
        observa(app, NSWindow.didMiniaturizeNotification) { !seVe($0) }
        observa(app, NSApplication.didHideNotification) { _ in true }
        observa(mac, NSWorkspace.screensDidSleepNotification) { _ in true }
        observa(mac, NSWorkspace.willSleepNotification) { _ in true }
        observa(mac, NSWorkspace.sessionDidResignActiveNotification) { _ in true }
        // Bloquear no siempre apaga la pantalla, y macOS solo lo cuenta por aquí.
        observa(sesion, Notification.Name("com.apple.screenIsLocked")) { _ in true }
        observa(sesion, Notification.Name("com.apple.screensaver.didstart")) { _ in true }
    }

    isolated deinit { for (centro, observador) in observadores { centro.removeObserver(observador) } }

    /// Si queda en pantalla una ventana principal, que es donde se dice que se está escuchando.
    static func hayVentana(sinContar cerrada: NSWindow?) -> Bool {
        NSApp.windows.contains {
            $0 !== cerrada && $0.isVisible && !$0.isMiniaturized
                && $0.identifier?.rawValue.hasPrefix(LimpiezaPreferencias.ventanaPrincipal) == true
        }
    }
}
