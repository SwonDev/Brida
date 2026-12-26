//
//  EscapeBrida.swift — qué cancela Escape en la ventana principal
//
//  Escape cancela lo que se ve, siempre igual: primero cierra la hoja, el diálogo, el menú o el
//  popover si los hay (lo hacen sus presentadores); si no, la sección visible cancela lo que
//  tiene en marcha (una generación del Estudio, una descarga que se va a cancelar, una respuesta
//  del Asistente o unas sugerencias abiertas). Cada vista registra su acción mientras está en
//  pantalla y la más reciente que cancela algo consume la tecla.
//

import AppKit
import GestorModelosCore
import SwiftUI

@MainActor
@Observable
final class EscapeBrida {
    static let compartida = EscapeBrida()

    private struct Registro {
        let id: UUID
        let cancelar: @MainActor () -> Bool
    }

    @ObservationIgnored private var registros: [Registro] = []

    /// Registra o sustituye la acción de Escape de una vista.
    func registrar(_ id: UUID, cancelar: @escaping @MainActor () -> Bool) {
        registros.removeAll { $0.id == id }
        registros.append(Registro(id: id, cancelar: cancelar))
    }

    func retirar(_ id: UUID) {
        registros.removeAll { $0.id == id }
    }

    /// Lo visible de la vista más reciente a la más antigua; la primera que cancela algo gana.
    @discardableResult
    func cancelar() -> Bool {
        for registro in registros.reversed() where registro.cancelar() { return true }
        return false
    }

    /// Si una capa, un menú o un popover de esa ventana están delante, Escape es suyo: se cierran ellos.
    /// Lo que esté delante en otra ventana no bloquea esta.
    static func algoDelante(en ventana: NSWindow) -> Bool {
        if NSApp.keyWindow === ventana, ventana is NSPanel { return true }
        return SuperposicionesBrida.hayCapaAbierta(en: ventana)
            || PresentadorMenuBrida.compartido.estaAbierto(en: ventana)
            || PopoverFlotanteBrida.hayAbierto(en: ventana)
    }
}

extension View {
    /// Mientras la vista está en pantalla, Escape la llama para cancelar lo que tiene en marcha.
    func escapeBrida(cancelar: @escaping @MainActor () -> Bool) -> some View {
        modifier(ModificadorEscapeBrida(cancelar: cancelar))
    }

    /// Escucha Escape en la ventana de esta vista (la principal): solo cuando no hay nada delante.
    func manejadorEscapeBrida() -> some View {
        background {
            MonitorEscapeVentana().frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }
}

private struct ModificadorEscapeBrida: ViewModifier {
    let cancelar: @MainActor () -> Bool
    @State private var id = UUID()
    @State private var sitio = SitioEscape()

    func body(content: Content) -> some View {
        content
            .background(AnclaEscape(sitio: sitio).frame(width: 0, height: 0).accessibilityHidden(true))
            .onAppear { EscapeBrida.compartida.registrar(id, cancelar: cancelar) }
            .onDisappear { EscapeBrida.compartida.retirar(id) }
            .accessibilityAction(.escape) {
                if let ventana = sitio.vista?.window, EscapeBrida.algoDelante(en: ventana) { return }
                _ = cancelar()
            }
    }
}

/// Dónde está la vista, para saber su ventana al pedir Escape por accesibilidad, que no trae ningún evento.
private final class SitioEscape {
    weak var vista: NSView?
}

private struct AnclaEscape: NSViewRepresentable {
    let sitio: SitioEscape

    func makeNSView(context: Context) -> NSView {
        let vista = NSView()
        sitio.vista = vista
        return vista
    }

    func updateNSView(_ vista: NSView, context: Context) { sitio.vista = vista }
}

extension NSWindow {
    /// Si `otra` es esta ventana o un panel que cuelga de ella.
    func abarca(_ otra: NSWindow?) -> Bool {
        var actual = otra
        while let ventana = actual {
            if ventana === self { return true }
            actual = ventana.parent
        }
        return false
    }
}

/// Instala un monitor local de teclado atado a la ventana en la que vive: Esc de otra ventana
/// (una ficha suelta, un panel flotante, un menú) no pasa por aquí.
struct MonitorEscapeVentana: NSViewRepresentable {
    func makeNSView(context: Context) -> VistaMonitorEscape {
        let vista = VistaMonitorEscape()
        vista.setAccessibilityElement(false)
        return vista
    }

    func updateNSView(_ vista: VistaMonitorEscape, context: Context) {}
}

final class VistaMonitorEscape: NSView {
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        quitarMonitor()
        guard let ventana = window else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak ventana] evento in
            guard evento.keyCode == 53, let ventana, evento.window === ventana else { return evento }
            let consumido = MainActor.assumeIsolated { () -> Bool in
                if let editor = ventana.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
                if EscapeBrida.algoDelante(en: ventana) { return false }
                return EscapeBrida.compartida.cancelar()
            }
            return consumido ? nil : evento
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { quitarMonitor() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func quitarMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
