//
//  PunteroQueMira.swift — distinguir a quien lleva el puntero a un sitio del sitio que llega debajo del puntero
//
//  Al abrir una sección, desplazar una lista o recolocarse la ventana, algo aparece debajo de un ratón que nadie ha
//  tocado y macOS avisa igual que si la persona lo hubiera señalado. Aquí solo cuenta si el ratón se está moviendo.
//

import AppKit

/// La decisión, sin ratón ni ventana, para poder probarla. Los tiempos son los de `NSEvent.timestamp`.
struct PunteroQueMira<Sitio: Equatable> {
    /// Un movimiento más viejo que esto no es el que ha traído el puntero hasta aquí.
    static var reciente: Double { 0.1 }

    private(set) var encima: Sitio?
    private var ultimo = -Double.infinity

    /// El puntero está ahora sobre `sitio`. Lo devuelve si ha llegado moviéndose.
    mutating func entra(en sitio: Sitio, a tiempo: Double) -> Sitio? {
        encima = sitio
        return tiempo - ultimo < Self.reciente ? sitio : nil
    }

    /// El ratón se ha movido. Devuelve lo que tiene debajo, si hay algo.
    mutating func seMueve(a tiempo: Double) -> Sitio? {
        ultimo = tiempo
        return encima
    }

    /// Ya no está sobre `sitio`. `false` si había entrado antes en otro: entonces no hay nada que soltar.
    mutating func sale(de sitio: Sitio) -> Bool {
        guard encima == sitio else { return false }
        encima = nil
        return true
    }
}

/// Los movimientos del ratón dentro de la app, mientras alguien los mira.
@MainActor
final class VigiaPuntero {
    private var monitor: Any?

    static var ahora: Double { ProcessInfo.processInfo.systemUptime }

    func empezar(_ alMoverse: @escaping @MainActor (Double) -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { evento in
            MainActor.assumeIsolated { alMoverse(Self.ahora) }
            return evento
        }
    }

    func parar() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
