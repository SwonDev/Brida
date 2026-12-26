//
//  MovimientoLista.swift — mientras una lista se mueve, solo se mueve
//
//  En cada fotograma del desplazamiento, SwiftUI buscaba qué fila hay bajo el puntero, recorriendo todos los botones de
//  todas, y la ventana volvía a calcular por dónde se la puede arrastrar. Era la mitad del trabajo y nadie apunta a una
//  fila en movimiento. Las dos cosas se dejan para cuando la lista se para, y vuelven antes si alguien pulsa.
//

import AppKit
import SwiftUI

@MainActor @Observable
final class MovimientoLista {
    private(set) var activo = false
    /// Cuántas veces ha echado a andar (pruebas).
    @ObservationIgnored private(set) var arranques = 0
    @ObservationIgnored private var ultimo = ContinuousClock.now
    @ObservationIgnored private var fin: Task<Void, Never>?
    /// La del `ScrollView`; la pone `contenidoDesplazable`.
    @ObservationIgnored weak var ventana: NSWindow?
    @ObservationIgnored private weak var sujeta: NSWindow?
    @ObservationIgnored private var monitor: Any?
    /// Alguien ha pulsado con la lista en marcha.
    @ObservationIgnored private var pulsada = false

    /// Sin moverse este rato, se ha parado. Entre dos pasos de una rueda pasa menos.
    static let calma: Duration = .milliseconds(120)

    /// Una sección puede irse con su lista en marcha: la ventana no se queda sujeta ni el vigilante de clics puesto.
    isolated deinit { parar() }

    /// La lista acaba de moverse.
    func pulso() {
        ultimo = .now
        guard !activo else { return }
        // La inercia sigue mientras el botón está abajo: si las filas dejaran de atender, el clic se perdería al soltarlo.
        if pulsada, NSEvent.pressedMouseButtons != 0 { return }
        pulsada = false
        activo = true
        arranques += 1
        sujeta = ventana
        if let ventana { VentanaSujeta.sujetar(ventana) }
        // Quien pulsa sobre la lista en marcha tiene que acertar: todo vuelve antes de que el clic llegue a su destino.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] evento in
            MainActor.assumeIsolated {
                self?.parar()
                self?.pulsada = true
                evento.window?.contentView?.layoutSubtreeIfNeeded()
            }
            return evento
        }
        fin = Task { [weak self] in
            while let espera = self?.falta {
                do { try await Task.sleep(for: espera) } catch { return }
            }
            self?.parar()
        }
    }

    private var falta: Duration? {
        let quieto = ultimo.duration(to: .now)
        return quieto < Self.calma ? Self.calma - quieto : nil
    }

    func parar() {
        guard activo else { return }
        fin?.cancel()
        fin = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let sujeta { VentanaSujeta.soltar(sujeta) }
        sujeta = nil
        activo = false
    }
}

/// Una ventana que no se puede mover no recalcula sus zonas de arrastre. Varias listas pueden pedirlo a la vez, y al soltarla
/// la última queda como estaba.
@MainActor
enum VentanaSujeta {
    private final class Sujecion {
        var veces = 0
        let movible: Bool
        init(movible: Bool) { self.movible = movible }
    }

    /// Una ventana que se cierra con su lista en marcha se va de aquí con ella: otra que ocupara su dirección no la hereda.
    private static let sujetas = NSMapTable<NSWindow, Sujecion>.weakToStrongObjects()

    static func sujetar(_ ventana: NSWindow) {
        let sujecion = sujetas.object(forKey: ventana) ?? Sujecion(movible: ventana.isMovable)
        sujecion.veces += 1
        sujetas.setObject(sujecion, forKey: ventana)
        ventana.isMovable = false
    }

    static func soltar(_ ventana: NSWindow) {
        guard let sujecion = sujetas.object(forKey: ventana) else { return }
        sujecion.veces -= 1
        guard sujecion.veces == 0 else { return }
        sujetas.removeObject(forKey: ventana)
        ventana.isMovable = sujecion.movible
    }
}

/// Las filas no atienden al puntero mientras su lista se mueve.
struct QuietaAlDesplazar: ViewModifier {
    let movimiento: MovimientoLista?

    func body(content: Content) -> some View {
        content.allowsHitTesting(movimiento?.activo != true)
    }
}
