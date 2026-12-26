//
//  TooltipBrida.swift — ayuda emergente propia en lugar de `.help`
//
//  Superficie opaca, borde de 1 pt en `lineaFuerte`, esquinas rectas y mono.
//  Aparece tras 0,6 s con el puntero quieto encima; si otra ayuda acaba de
//  cerrarse, la siguiente sale casi al momento (0,1 s), como recorrer una
//  barra de iconos. Se cierra al salir, al hacer clic, al desplazar o al
//  pulsar una tecla.
//
//  Se dibuja en un único panel sin bordes, que no se activa ni recibe el
//  puntero, por encima de la ventana: así ningún `ScrollView` la recorta ni
//  una fila posterior la tapa. VoiceOver recibe el mismo texto como
//  sugerencia (`accessibilityHint`), igual que hacía `.help`.
//
//  Coste: solo `onHover` en cada vista; el panel se crea la primera vez y
//  se reutiliza. El monitor de eventos existe solo mientras hay una ayuda
//  pendiente o visible.
//

import AppKit
import GestorModelosCore
import SwiftUI

extension View {
    /// Ayuda emergente de Brida. Un texto vacío o `nil` no muestra nada.
    /// `inmediato` la muestra casi al instante: lo usa el raíl compacto, donde
    /// el nombre de la sección es la única pista y no hay que esperar 0,6 s.
    func tooltipBrida(_ texto: String?, inmediato: Bool = false) -> some View {
        modifier(ModificadorTooltipBrida(texto: texto ?? "", inmediato: inmediato))
    }

    /// Ayuda que solo se compone al pasar el puntero: para las listas, donde componerla en cada fila que aparece se nota
    /// al desplazar. No añade pista de VoiceOver; quien la usa pone la suya.
    func tooltipBrida(alPasar texto: @escaping () -> String) -> some View {
        modifier(ModificadorTooltipAlPasar(texto: texto))
    }
}

private struct ModificadorTooltipBrida: ViewModifier {
    let texto: String
    var inmediato = false
    @State private var token = UUID()

    func body(content: Content) -> some View {
        if texto.isEmpty {
            content
        } else {
            content
                .onHover { dentro in
                    if dentro {
                        GestorTooltipBrida.compartido.programar(texto, token: token, inmediato: inmediato)
                    } else {
                        GestorTooltipBrida.compartido.retirar(token: token)
                    }
                }
                .onDisappear { GestorTooltipBrida.compartido.retirar(token: token) }
                .accessibilityHint(texto)
        }
    }
}

private struct ModificadorTooltipAlPasar: ViewModifier {
    let texto: () -> String
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onHover { dentro in
                if dentro {
                    GestorTooltipBrida.compartido.programar(texto(), token: token, inmediato: false)
                } else {
                    GestorTooltipBrida.compartido.retirar(token: token)
                }
            }
            .onDisappear { GestorTooltipBrida.compartido.retirar(token: token) }
    }
}

/// Vista de la ayuda: mono 11 pt, ancho máximo de 320 pt y salto de línea.
struct VistaTooltipBrida: View {
    let texto: String
    var body: some View {
        AnchoDeTexto(maximo: GestorTooltipBrida.anchoMaximo) {
            Text(texto)
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.texto)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Estilo.superficieOpaca, in: Estilo.forma(.control))
        .overlay { Estilo.forma(.control).strokeBorder(Estilo.lineaFuerte, lineWidth: 1) }
        .fixedSize()
        .accessibilityRepresentation { RepresentacionAccesibleTooltip(texto: texto) }
    }
}

/// El texto en una línea si cabe en el máximo; si no, con ese ancho y el alto de todas sus líneas. Un `fixedSize` sobre
/// un `frame(maxWidth:)` toma el alto de la frase sin partir, y las demás líneas se salían de la caja.
private struct AnchoDeTexto: Layout {
    let maximo: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let texto = subviews.first else { return .zero }
        let deUnaLinea = texto.sizeThatFits(.unspecified)
        return deUnaLinea.width <= maximo ? deUnaLinea : texto.sizeThatFits(ProposedViewSize(width: maximo, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Presentador único de las ayudas emergentes.
@MainActor
final class GestorTooltipBrida {
    static let compartido = GestorTooltipBrida()

    static let retardo: Duration = .milliseconds(600)
    static let retardoCalido: Duration = .milliseconds(100)
    /// Raíl compacto: el nombre tiene que salir al posar el puntero, sin espera.
    static let retardoInmediato: Duration = .milliseconds(40)
    /// Tras cerrar una ayuda, durante este tiempo la siguiente sale sin esperar.
    static let ventanaCalida: TimeInterval = 0.8
    static let anchoMaximo: CGFloat = 320

    private var panel: NSPanel?
    private var anfitrion: NSHostingView<AnyView>?
    private var tokenActual: UUID?
    private var pendiente: Task<Void, Never>?
    private var monitor: Any?
    private var ultimoCierre = Date.distantPast
    /// Otra ayuda acaba de estar a la vista.
    private var enCaliente = false
    /// Texto visible ahora mismo (pruebas).
    private(set) var textoVisible: String?

    /// Retardo que corresponde ahora: corto si otra ayuda acaba de cerrarse.
    func retardoActual(ahora: Date = Date()) -> Duration {
        if textoVisible != nil || ahora.timeIntervalSince(ultimoCierre) < Self.ventanaCalida {
            return Self.retardoCalido
        }
        return Self.retardo
    }

    func programar(_ texto: String, token: UUID, inmediato: Bool = false) {
        let espera = inmediato ? Self.retardoInmediato : retardoActual()
        enCaliente = retardoActual() == Self.retardoCalido
        ocultarPanel()
        tokenActual = token
        instalarMonitor()
        pendiente?.cancel()
        pendiente = Task { [weak self] in
            try? await Task.sleep(for: espera)
            guard !Task.isCancelled, let self, self.tokenActual == token else { return }
            self.mostrar(texto)
        }
    }

    func retirar(token: UUID) {
        guard tokenActual == token else { return }
        cerrar()
    }

    @discardableResult
    func cerrar() -> Bool {
        // Cada rueda llega aquí: sin ayuda pendiente, visible ni monitor no hay nada que cerrar.
        guard pendiente != nil || tokenActual != nil || textoVisible != nil || monitor != nil else { return false }
        pendiente?.cancel()
        pendiente = nil
        tokenActual = nil
        if textoVisible != nil { ultimoCierre = Date() }
        ocultarPanel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        return true
    }

    private func ocultarPanel() {
        // Al desplazar, el puntero cruza decenas de filas por segundo: sin ayuda a la vista no hay ventana que quitar.
        guard textoVisible != nil else { return }
        panel?.orderOut(nil)
        textoVisible = nil
    }

    private func instalarMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
        ) { evento in
            MainActor.assumeIsolated { GestorTooltipBrida.compartido.cerrar() }
            return evento
        }
    }

    private func mostrar(_ texto: String) {
        let raton = NSEvent.mouseLocation
        let numero = NSWindow.windowNumber(at: raton, belowWindowWithWindowNumber: 0)
        let ventana = NSApp.window(withWindowNumber: numero) ?? NSApp.keyWindow
        // Sin ventana de Brida bajo el puntero (otra app delante), no se muestra.
        guard let ventana, ventana.isVisible, ventana !== panel else { return }

        let panel = self.panel ?? crearPanel()
        panel.appearance = ventana.effectiveAppearance
        let contenido = AnyView(
            VistaTooltipBrida(texto: texto)
                .environment(\.colorScheme, ventana.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light)
        )
        anfitrion?.rootView = contenido
        guard let anfitrion else { return }
        let tamano = anfitrion.fittingSize
        let pantalla = (ventana.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        panel.setFrame(Self.marco(tamano: tamano, raton: raton, pantalla: pantalla), display: true)
        // La primera se funde; las siguientes, al recorrer una barra, salen ya puestas. Tampoco se funde
        // si macOS pide menos transparencia.
        let enSeco = enCaliente || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        AparicionPanelBrida.preparar(panel, enSeco: enSeco)
        panel.orderFront(nil)
        AparicionPanelBrida.mostrar(panel, ancla: CGRect(origin: raton, size: .zero), enSeco: enSeco)
        textoVisible = texto
    }

    /// Debajo y a la derecha del puntero; si no cabe, encima o desplazada a la
    /// izquierda. Función pura (pruebas).
    static func marco(tamano: CGSize, raton: CGPoint, pantalla: CGRect) -> CGRect {
        var origen = CGPoint(x: raton.x + 2, y: raton.y - 22 - tamano.height)
        if origen.y < pantalla.minY { origen.y = raton.y + 12 }
        if origen.x + tamano.width > pantalla.maxX { origen.x = pantalla.maxX - tamano.width - 4 }
        origen.x = max(pantalla.minX + 4, origen.x)
        return CGRect(origin: origen, size: tamano)
    }

    private func crearPanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityElement(false)
        let anfitrion = NSHostingView(rootView: AnyView(EmptyView()))
        panel.contentView = anfitrion
        self.anfitrion = anfitrion
        self.panel = panel
        return panel
    }
}
