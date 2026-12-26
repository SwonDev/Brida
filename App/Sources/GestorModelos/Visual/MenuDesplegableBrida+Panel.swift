//
//  MenuDesplegableBrida+Panel.swift — panel, teclado y accesibilidad del menú propio
//
//  Segunda mitad de `MenuDesplegableBrida.swift`: el panel sin bordes que no
//  pasa a ser ventana clave, los monitores locales y globales de teclado y
//  ratón, el contenedor y los elementos que ve VoiceOver, la vista de las
//  filas y el ancla del disparador. La lógica pura y el presentador están en
//  el otro archivo; el comportamiento es el mismo.
//

import AppKit
import GestorModelosCore
import SwiftUI

// MARK: - Presentador: teclado, ratón, monitores y panel

extension PresentadorMenuBrida {
    static func tecla(de evento: NSEvent) -> NavegacionMenuBrida.Tecla {
        switch evento.keyCode {
        case 125: return .abajo
        case 126: return .arriba
        case 115, 116: return .primera
        case 119, 121: return .ultima
        case 36, 76, 49: return .activar
        case 53: return .cerrar
        default:
            guard let texto = evento.charactersIgnoringModifiers, let caracter = texto.first,
                  caracter.isLetter || caracter.isNumber || caracter.isPunctuation else { return .ignorar }
            return .letra(String(caracter))
        }
    }

    private func manejarRaton(_ evento: NSEvent) -> Bool {
        guard let panel, let contenedor else { return true }
        guard evento.window === panel else {
            // Clic fuera: cierra y no llega a la ventana, como el menú del sistema.
            if evento.type != .scrollWheel, evento.type != .leftMouseUp, evento.type != .rightMouseUp {
                cerrar()
                return false
            }
            if evento.type == .scrollWheel { cerrar(animar: false) }
            return true
        }
        let punto = contenedor.convert(evento.locationInWindow, from: nil)
        switch evento.type {
        case .leftMouseUp, .rightMouseUp:
            if let indice = fila(en: punto) { activar(indice) }
        case .scrollWheel:
            let delta = evento.scrollingDeltaY
            if abs(delta) > 0.5 { desplazar(delta > 0 ? -1 : 1) }
        default:
            break
        }
        return false
    }

    func anunciarResaltada() {
        guard let contenedor else { return }
        NSAccessibility.post(element: contenedor, notification: .selectedChildrenChanged)
        if let indice = navegacion.resaltada, let elemento = contenedor.elemento(indice) {
            NSAccessibility.post(element: elemento, notification: .focusedUIElementChanged)
        }
    }

    /// Teclado y ratón del menú abierto, con los monitores comunes de los paneles flotantes.
    func alEvento(_ evento: NSEvent) -> Bool {
        guard estaAbierto else { return true }
        return evento.type == .keyDown ? manejarTecla(evento) : manejarRaton(evento)
    }

    func instalarMonitores(ventana: NSWindow) {
        monitores = MonitoresPanelBrida(
            ventana: ventana, globales: Self.menuDeCaptura == nil,
            alEvento: { [weak self] evento in self?.alEvento(evento) ?? true },
            alCerrar: { [weak self] in self?.cerrar(animar: false) })
    }

    func quitarMonitores() {
        monitores?.detener()
        monitores = nil
    }

    func crearPanel() -> PanelFlotanteBrida {
        let panel = PanelFlotanteBrida.crear(sinCaptura: Self.menuDeCaptura == nil)
        let contenedor = ContenedorMenuBrida()
        contenedor.presentador = self
        let anfitrion = NSHostingView(rootView: AnyView(EmptyView()))
        anfitrion.sizingOptions = []
        anfitrion.setAccessibilityElement(false)
        anfitrion.translatesAutoresizingMaskIntoConstraints = true
        anfitrion.autoresizingMask = [.width, .height]
        contenedor.addSubview(anfitrion)
        panel.contentView = contenedor
        anfitrion.frame = contenedor.bounds
        self.contenedor = contenedor
        self.anfitrion = anfitrion
        self.panel = panel
        return panel
    }
}

/// Contenido del panel: recibe el puntero (la vista SwiftUI solo dibuja) y
/// expone a VoiceOver el rol de menú con sus elementos.
final class ContenedorMenuBrida: NSView {
    weak var presentador: PresentadorMenuBrida?
    private var elementos: [ElementoMenuAccesible] = []
    private var area: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let nueva = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                                   owner: self, userInfo: nil)
        addTrackingArea(nueva)
        area = nueva
    }

    override func mouseMoved(with event: NSEvent) {
        presentador?.resaltar(presentador?.fila(en: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) { presentador?.resaltar(nil) }

    func reconstruirAccesibilidad(total: Int) {
        elementos = (0..<total).map { ElementoMenuAccesible(indice: $0, contenedor: self) }
    }

    func elemento(_ indice: Int) -> ElementoMenuAccesible? {
        elementos.indices.contains(indice) ? elementos[indice] : nil
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menu }
    override func accessibilityLabel() -> String? { presentador?.titulo }
    override func accessibilityChildren() -> [Any]? {
        guard let presentador else { return [] }
        let visibles = presentador.inicio..<min(elementos.count, presentador.inicio + presentador.visibles)
        return Array(elementos[visibles])
    }
    override func accessibilitySelectedChildren() -> [Any]? {
        presentador?.navegacion.resaltada.flatMap(elemento).map { [$0] } ?? []
    }
}

/// Opción del menú para VoiceOver: rol de elemento de menú y pulsación.
/// `NSAccessibilityElement` no está aislado; AppKit lo consulta en el hilo principal.
nonisolated final class ElementoMenuAccesible: NSAccessibilityElement {
    let indice: Int
    nonisolated(unsafe) weak var contenedor: ContenedorMenuBrida?

    init(indice: Int, contenedor: ContenedorMenuBrida) {
        self.indice = indice
        self.contenedor = contenedor
        super.init()
    }

    private func leer<T: Sendable>(_ valor: @MainActor (PresentadorMenuBrida, AccionMenuBrida) -> T, si falta: T) -> T {
        let contenedor = contenedor
        let indice = indice
        return MainActor.assumeIsolated {
            guard let presentador = contenedor?.presentador, presentador.acciones.indices.contains(indice) else { return falta }
            return valor(presentador, presentador.acciones[indice])
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menuItem }
    override func accessibilityLabel() -> String? { leer({ $1.titulo }, si: nil) }
    override func accessibilityIdentifier() -> String? { leer({ $1.identificador }, si: nil) }
    override func accessibilityValue() -> Any? {
        let marcada: Bool = leer({ $1.marcada }, si: false)
        return marcada ? "marcado" : nil
    }
    override func isAccessibilityEnabled() -> Bool { leer({ $1.habilitada }, si: false) }
    override func isAccessibilitySelected() -> Bool {
        let indice = indice
        return leer({ presentador, _ in presentador.navegacion.resaltada == indice }, si: false)
    }
    override func accessibilityParent() -> Any? { contenedor }
    override func accessibilityFrame() -> NSRect {
        let indice = indice
        return leer({ presentador, _ in presentador.marcoPantalla(fila: indice) }, si: .zero)
    }
    override func accessibilityActionNames() -> [NSAccessibility.Action] { [.press] }
    override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        guard action == .press else { return }
        _ = accessibilityPerformPress()
    }
    override func accessibilityPerformPress() -> Bool {
        let indice = indice
        return leer({ presentador, accion in
            guard accion.habilitada else { return false }
            presentador.activar(indice)
            return true
        }, si: false)
    }
}

// MARK: - Vista

/// Lista del menú: superficie del estilo, borde de 1 pt, filas de alto fijo,
/// fila resaltada con la marca del estilo y el visto de su juego de iconos en la opción elegida.
struct VistaMenuDesplegableBrida: View {
    let presentador: PresentadorMenuBrida

    var body: some View {
        let acciones = presentador.acciones
        let fin = min(acciones.count, presentador.inicio + presentador.visibles)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(presentador.inicio..<max(presentador.inicio, fin), id: \.self) { indice in
                if presentador.separaAntes(de: indice) {
                    ReglaBrida()
                        .padding(.horizontal, 10)
                        .frame(height: PresentadorMenuBrida.altoSeparador)
                }
                FilaMenuDesplegable(accion: acciones[indice],
                                    resaltada: presentador.navegacion.resaltada == indice,
                                    conMarcas: acciones.contains(where: \.marcada))
            }
        }
        .padding(.vertical, PresentadorMenuBrida.relleno)
        .frame(minWidth: PresentadorMenuBrida.anchoMinimo, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { FondoFlotante() }
        .overlay(alignment: .trailing) { indicadorDesplazamiento(total: acciones.count) }
        .overlay { Estilo.forma(.flotante).strokeBorder(Estilo.lineaFuerte, lineWidth: 1) }
        .clipShape(Estilo.forma(.flotante))
    }

    /// Si no caben todas las filas, una barra fina indica la posición.
    @ViewBuilder
    private func indicadorDesplazamiento(total: Int) -> some View {
        if presentador.visibles < total, total > 0 {
            GeometryReader { area in
                let alto = area.size.height * CGFloat(presentador.visibles) / CGFloat(total)
                Rectangle().fill(Estilo.textoSecundario)
                    .frame(width: 2, height: alto)
                    .offset(y: area.size.height * CGFloat(presentador.inicio) / CGFloat(total))
            }
            .frame(width: 2)
            .padding(.trailing, 2)
        }
    }
}

private struct FilaMenuDesplegable: View {
    let accion: AccionMenuBrida
    let resaltada: Bool
    /// Alguna opción del menú va marcada: todas guardan el hueco, para que los rótulos no bailen.
    let conMarcas: Bool

    var body: some View {
        // Desactivado con su token (legible a ≥ 4,5:1), nunca atenuando la fila entera.
        let color = !accion.habilitada ? Estilo.textoDesactivado
            : (resaltada ? Estilo.textoElegido() : (accion.destructiva ? Estilo.estadoError : Estilo.texto))
        HStack(spacing: 8) {
            if conMarcas { IconoPixel(.cabe).foregroundStyle(color).opacity(accion.marcada ? 1 : 0) }
            Text(accion.titulo)
                .font(Estilo.mono(12))
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.leading, conMarcas ? 6 : 10).padding(.trailing, 10)
        .frame(height: PresentadorMenuBrida.altoFila)
        .fondoElegido(resaltada && accion.habilitada)
        // Con esquinas redondas, lo resaltado va dentro del menú y su esquina casa con la de fuera; con esquinas
        // rectas llega de lado a lado, como en una terminal.
        .padding(.horizontal, Estilo.ficha.forma.radioPanel > 0 ? PresentadorMenuBrida.relleno : 0)
    }
}

// MARK: - Ancla

/// Vista de AppKit tras el disparador para saber su rectángulo de pantalla.
struct AnclaMenuBrida: NSViewRepresentable {
    let referencia: ReferenciaAncla

    func makeNSView(context: Context) -> NSView {
        let vista = VistaAncla()
        referencia.vista = vista
        return vista
    }

    func updateNSView(_ nsView: NSView, context: Context) { referencia.vista = nsView }

    private final class VistaAncla: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

final class ReferenciaAncla {
    weak var vista: NSView?

    var ventana: NSWindow? { vista?.window }

    /// Rectángulo del disparador en coordenadas de pantalla.
    var marcoPantalla: CGRect? {
        guard let vista, let ventana = vista.window else { return nil }
        return ventana.convertToScreen(vista.convert(vista.bounds, to: nil))
    }

    /// Parte del disparador que se ve, en pantalla: `visibleRect` ya descuenta el recorte de los scroll
    /// y de la ventana que lo contienen; además se recorta con el área útil de la pantalla. Vacía si no
    /// se ve; nil si no tiene ventana o la ventana está minimizada.
    var areaVisiblePantalla: CGRect? {
        guard let vista, let ventana = vista.window, !ventana.isMiniaturized else { return nil }
        var area = ventana.convertToScreen(vista.convert(vista.visibleRect, to: nil))
        if let pantalla = (NSScreen.screens.first { $0.frame.intersects(area) } ?? ventana.screen)?.visibleFrame {
            area = area.intersection(pantalla)
        }
        return area.isNull ? .zero : area
    }
}
