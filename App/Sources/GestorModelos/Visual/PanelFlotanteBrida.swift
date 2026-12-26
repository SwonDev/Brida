//
//  PanelFlotanteBrida.swift — panel flotante común de los menús y de los popovers
//
//  Los menús propios (`MenuDesplegableBrida`) y los popovers de filtros (`popoverBrida`)
//  se dibujan en un panel sin bordes, hijo de la ventana, por encima de todo el contenido:
//  un overlay de SwiftUI no puede pintarse de forma fiable sobre un `NSScrollView`.
//  Este archivo reúne lo que comparten: el panel que nunca pasa a ser ventana clave, los
//  monitores que lo cierran (Esc, clic fuera, pérdida de foco, movimiento de la ventana),
//  la colocación bajo el ancla y el controlador de popovers.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Panel que nunca pasa a ser ventana clave ni principal: el primer respondedor sigue en la ventana,
/// y así Copiar o Escribir llegan al campo correcto. Es el que usan los menús propios.
class PanelFlotanteBrida: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Configuración común de los paneles flotantes. En capturas no se oculta al perder la activación.
    static func crear(sinCaptura: Bool) -> PanelFlotanteBrida {
        let panel = PanelFlotanteBrida(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: true)
        configurar(panel, sinCaptura: sinCaptura)
        return panel
    }

    static func configurar(_ panel: PanelFlotanteBrida, sinCaptura: Bool) {
        panel.isFloatingPanel = true
        panel.isMovable = false
        panel.level = .popUpMenu
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentMinSize = .zero
        panel.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                      height: CGFloat.greatestFiniteMagnitude)
        panel.hidesOnDeactivate = sinCaptura
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
    }
}

/// Panel del popover de filtros: a diferencia del menú, sí puede ser ventana
/// clave. Solo así el teclado entra en él: la primera opción queda enfocada y Tab
/// circula dentro hasta Escape. Sigue sin ser principal, así que la ventana de la
/// app conserva su marco y su papel de ventana principal.
final class PanelFocoFlotanteBrida: PanelFlotanteBrida {
    override var canBecomeKey: Bool { true }

    /// VoiceOver anuncia el panel como diálogo, no como una ventana de sistema suelta.
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .dialog }

    static func crearFoco(sinCaptura: Bool) -> PanelFocoFlotanteBrida {
        let panel = PanelFocoFlotanteBrida(contentRect: .zero, styleMask: [.borderless],
                                           backing: .buffered, defer: true)
        configurar(panel, sinCaptura: sinCaptura)
        panel.autorecalculatesKeyViewLoop = true
        return panel
    }
}

/// Origem de la apertura del popover. Solo se robó el foco al campo de texto
/// cuando el disparador se activó con Espacio o Retorno; un clic no lo hace.
/// Función pura sobre el evento actual de `NSApp`.
nonisolated enum OrigemAberturaPopoverBrida {
    static func esTeclado(_ evento: NSEvent?) -> Bool {
        guard let evento, evento.type == .keyDown || evento.type == .keyUp else { return false }
        return [36, 49, 76].contains(Int(evento.keyCode)) // Retorno, Espacio, Retorno del teclado numérico
    }
}

// MARK: - Monitores

/// Monitores de un panel flotante abierto: teclado y ratón locales, clics en otras apps y
/// cierre cuando la ventana pierde el foco o se mueve o redimensiona.
@MainActor
final class MonitoresPanelBrida {
    private var local: Any?
    private var global: Any?
    private var observadores: [NSObjectProtocol] = []

    /// Política pura: la ventana madre pierde la clave cuando el popover
    /// abierto desde el teclado se hace clave. Eso no es un abandono: solo se
    /// cierra por didResignKey si el popover se abrió con el ratón.
    static func debeCerrarSiPadrePierdeFoco(porTeclado: Bool) -> Bool { !porTeclado }

    /// `alEvento` devuelve `true` si el evento sigue su camino; `alCerrar` cierra el panel por el entorno.
    /// `globales` false (capturas) no instala los monitores de otras apps ni los de la ventana.
    /// `cerrarSiPadrePierdeFoco` false la usa el popover abierto con el teclado.
    /// `alRevisar` se llama cuando algo puede haber sacado el disparador de la vista (scroll, minimizar):
    /// quien lo recibe decide si el panel se cierra o se recoloca.
    init(ventana: NSWindow, globales: Bool, cerrarSiPadrePierdeFoco: Bool = true,
         alEvento: @escaping @MainActor @Sendable (NSEvent) -> Bool,
         alCerrar: @escaping @MainActor @Sendable () -> Void,
         alRevisar: (@MainActor @Sendable () -> Void)? = nil) {
        local = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .scrollWheel,
        ]) { evento in
            let dejarPasar = MainActor.assumeIsolated { alEvento(evento) }
            return dejarPasar ? evento : nil
        }
        // En capturas la app puede seguir inactiva tras lanzarla: el panel no se cierra por ello.
        guard globales else { return }
        // Un clic en otra app también lo cierra (los clics no piden permisos).
        global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in
            MainActor.assumeIsolated { alCerrar() }
        }
        let centro = NotificationCenter.default
        let alTerminar: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { alCerrar() }
        }
        observadores = [
            centro.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main,
                               using: alTerminar),
        ]
        if cerrarSiPadrePierdeFoco {
            observadores.append(centro.addObserver(forName: NSWindow.didResignKeyNotification, object: ventana,
                                                   queue: .main, using: alTerminar))
        }
        observadores += [
            centro.addObserver(forName: NSWindow.willCloseNotification, object: ventana, queue: .main,
                               using: alTerminar),
            centro.addObserver(forName: NSWindow.didMoveNotification, object: ventana, queue: .main,
                               using: alTerminar),
            centro.addObserver(forName: NSWindow.didResizeNotification, object: ventana, queue: .main,
                               using: alTerminar),
        ]
        guard let alRevisar else { return }
        // Solo las vistas de desplazamiento avisan de sus cambios de contenido; el panel no se realimenta.
        let alCambiar: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { alRevisar() }
        }
        observadores += [
            centro.addObserver(forName: NSView.boundsDidChangeNotification, object: nil, queue: .main,
                               using: alCambiar),
            centro.addObserver(forName: NSWindow.didMiniaturizeNotification, object: ventana, queue: .main,
                               using: alCambiar),
            centro.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: ventana, queue: .main,
                               using: alCambiar),
        ]
    }

    func detener() {
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
        local = nil
        global = nil
        observadores.forEach(NotificationCenter.default.removeObserver)
        observadores = []
    }
}

// MARK: - Colocación (lógica pura)

/// Popover de filtros: debajo de su disparador con 4 pt de separación.
nonisolated enum ColocacionPopoverBrida {
    static let separacion: CGFloat = 4

    /// Acota el tamaño calculado del contenido a valores finitos y dentro del área útil de la pantalla.
    static func tamanoAcotado(_ tamano: CGSize, pantalla: CGRect) -> CGSize {
        let maxAncho = max(1, pantalla.width.isFinite ? pantalla.width : 1)
        let maxAlto = max(1, pantalla.height.isFinite ? pantalla.height : 1)
        let ancho = tamano.width.isFinite && tamano.width > 0 ? min(tamano.width, maxAncho) : 1
        let alto = tamano.height.isFinite && tamano.height > 0 ? min(tamano.height, maxAlto) : 1
        return CGSize(width: ancho, height: alto)
    }

    /// Marco en coordenadas de pantalla (origen abajo): debajo del ancla y alineado a su borde
    /// izquierdo; si no cabe debajo, se voltea encima; sin margen dentro de la pantalla.
    static func marco(tamano: CGSize, ancla: CGRect, pantalla: CGRect) -> CGRect {
        ColocacionMenuBrida.marco(tamano: tamanoAcotado(tamano, pantalla: pantalla),
                                  ancla: ancla, pantalla: pantalla, separacion: separacion)
    }
}

/// Qué hace el popover con su disparador según esté a la vista.
enum DecisionAnclaBrida: Equatable, Sendable {
    case abrir, mantener, cerrar
}

/// Visibilidad del disparador de un popover. Lógica pura: el adaptador le pasa el marco del ancla y el
/// área donde se ve (ya recortada por el scroll, la ventana y la pantalla).
nonisolated enum VisibilidadAnclaBrida {
    /// Visible si la parte del ancla dentro del área cubre al menos la mitad de su superficie. Con menos,
    /// el popover quedaría flotando suelto bajo una cabecera que ya no se ve; tocar el borde no basta.
    static func estaVisible(ancla: CGRect, area: CGRect) -> Bool {
        guard ancla.width > 0, ancla.height > 0 else { return false }
        let cruce = ancla.intersection(area)
        guard !cruce.isNull else { return false }
        return cruce.width * cruce.height >= ancla.width * ancla.height / 2
    }

    /// Decide con el disparador en `ancla` y el área visible `visible` (nil si la ventana está minimizada
    /// o no hay área): abre si no estaba abierto y se ve; se cierra si estaba abierto y ya no se ve;
    /// en cualquier otro caso se mantiene. Sin marco, nunca se ve.
    static func decidir(ancla: CGRect?, visible: CGRect?, estaAbierto: Bool) -> DecisionAnclaBrida {
        let visibleAhora: Bool
        if let ancla, let visible {
            visibleAhora = estaVisible(ancla: ancla, area: visible)
        } else {
            visibleAhora = false
        }
        switch (visibleAhora, estaAbierto) {
        case (true, false): return .abrir
        case (false, true): return .cerrar
        default: return .mantener
        }
    }
}

// MARK: - Popover

/// Popover propio: un panel hijo de la ventana con el contenido del disparador, bajo su ancla.
/// Como mucho uno abierto a la vez. Se cierra con Esc, con un clic fuera o al perder el foco;
/// en esos casos avisa al disparador (`alCerrarPorEntorno`) para que suelte su estado.
@MainActor
final class PopoverFlotanteBrida {
    private static weak var abierto: PopoverFlotanteBrida?

    /// Si el popover abierto pertenece a esa ventana.
    static func hayAbierto(en ventana: NSWindow) -> Bool {
        guard let abierto, abierto.estaAbierto else { return false }
        return ventana.abarca(abierto.ventanaDisparadora)
    }

    private(set) var estaAbierto = false
    /// Lo llama el entorno al cerrar (Esc, clic fuera, pérdida de foco): el disparador pone su estado a «cerrado».
    var alCerrarPorEntorno: (() -> Void)?
    /// Solo al cerrar con Escape. Devuelve el foco al disparador; un clic fuera
    /// no debe robárselo a la app en la que se ha pulsado.
    var alCerrarPorTeclado: (() -> Void)?
    /// Invocado cuando el panel abierto con teclado se hace clave, para que
    /// SwiftUI enfoque la primera `FiltroOpcionBrida` vía `@FocusState`.
    var alHacerseClave: (() -> Void)?
    /// Gestiona Tab y Mayúsculas+Tab de forma cíclica dentro del panel.
    /// Devuelve `true` si la pulsación fue consumida.
    var alTabular: ((_ retroceder: Bool) -> Bool)?
    /// Pruebas: sin ponerlo en pantalla ni instalar monitores.
    var mostrarEnPantalla = true
    /// El panel se abrió desde el teclado, así que debe poder ser clave.
    private(set) var abridoPorTeclado = false

    private var panel: PanelFlotanteBrida?
    private weak var ventanaDisparadora: NSWindow?
    private var anfitrion: NSHostingView<AnyView>?
    private var monitores: MonitoresPanelBrida?
    /// Estado actual del disparador (marco y área visible en pantalla), para revisarlo con el popover abierto.
    var estadoAncla: (() -> (marco: CGRect?, area: CGRect?))?

    /// Abre el popover con `contenido` bajo `ancla` (rectángulo de pantalla) dentro de `ventana`.
    /// `porTeclado` lo activa el disparador cuando la pulsación viene de Tab/Espacio/Retorno.
    func abrir(contenido: AnyView, ancla: CGRect, ventana: NSWindow, porTeclado: Bool = false) {
        if let otro = Self.abierto, otro !== self { otro.cerrar(animar: false, avisar: true) }
        cerrar(animar: false)
        abridoPorTeclado = porTeclado
        ventanaDisparadora = ventana
        let marcoPadre = ventana.frame
        let panel = self.panel ?? crearPanel()
        guard let anfitrion else { return }
        anfitrion.rootView = contenido
        panel.appearance = ventana.effectiveAppearance
        let pantalla = pantallaDe(ancla: ancla, ventana: ventana)
        let tamano = ColocacionPopoverBrida.tamanoAcotado(anfitrion.fittingSize, pantalla: pantalla)
        let marco = ColocacionPopoverBrida.marco(tamano: tamano, ancla: ancla, pantalla: pantalla)
        panel.setContentSize(marco.size)
        panel.setFrame(marco, display: true)
        ventana.addChildWindow(panel, ordered: .above)
        if ventana.frame != marcoPadre { ventana.setFrame(marcoPadre, display: false) }
        estaAbierto = true
        Self.abierto = self
        guard mostrarEnPantalla else { return }
        monitores = MonitoresPanelBrida(
            ventana: ventana, globales: ArgumentosCaptura.valor("menu-abierto") == nil,
            cerrarSiPadrePierdeFoco: MonitoresPanelBrida.debeCerrarSiPadrePierdeFoco(porTeclado: porTeclado),
            alEvento: { [weak self] evento in self?.alEvento(evento) ?? true },
            alCerrar: { [weak self] in self?.cerrar(animar: false, avisar: true) },
            alRevisar: { [weak self] in self?.revisarAncla() })
        // Sale de su botón; con el teclado, en seco.
        AparicionPanelBrida.preparar(panel, enSeco: porTeclado)
        if porTeclado {
            // El panel de filtros es clave solo en este caso: la primera opción
            // queda enfocada y Tab circula dentro. La ventana sigue siendo
            // principal y conserva su marco.
            panel.makeKeyAndOrderFront(nil)
            if panel.firstResponder == nil || panel.firstResponder === panel {
                panel.makeFirstResponder(anfitrion)
            }
            alHacerseClave?()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, self.estaAbierto, let panel = self.panel else { return }
                panel.makeKey()
                self.alHacerseClave?()
                NSAccessibility.post(element: panel, notification: .focusedWindowChanged)
                if let enfocado = panel.accessibilityFocusedUIElement {
                    NSAccessibility.post(element: enfocado, notification: .focusedUIElementChanged)
                }
            }
        } else {
            panel.orderFront(nil)
        }
        if ventana.frame != marcoPadre { ventana.setFrame(marcoPadre, display: false) }
        AparicionPanelBrida.mostrar(panel, ancla: ancla, enSeco: porTeclado)
    }

    /// Sustituye el contenido de un popover abierto (los filtros cambian mientras está abierto).
    func actualizarContenido(_ contenido: AnyView) {
        guard estaAbierto, let anfitrion else { return }
        let ventana = panel?.parent
        let marcoPadre = ventana?.frame
        anfitrion.rootView = contenido
        if let panel, let ventana, let ancla = estadoAncla?().marco {
            let pantalla = pantallaDe(ancla: ancla, ventana: ventana)
            let tamano = ColocacionPopoverBrida.tamanoAcotado(anfitrion.fittingSize, pantalla: pantalla)
            let nuevo = ColocacionPopoverBrida.marco(tamano: tamano, ancla: ancla, pantalla: pantalla)
            if nuevo != panel.frame {
                panel.setContentSize(nuevo.size)
                panel.setFrame(nuevo, display: true)
            }
        }
        if let ventana, let marcoPadre, ventana.frame != marcoPadre {
            ventana.setFrame(marcoPadre, display: false)
        }
    }

    /// Con el popover abierto: se cierra si el disparador ya no se ve (scroll, ventana minimizada) y, si
    /// sigue visible, se recoloca bajo él (el scroll por teclado o programático lo mueve).
    func revisarAncla() {
        guard estaAbierto, let panel, let ventana = panel.parent, let estado = estadoAncla?() else { return }
        switch VisibilidadAnclaBrida.decidir(ancla: estado.marco, visible: estado.area, estaAbierto: true) {
        case .cerrar:
            cerrar(animar: false, avisar: true)
        case .abrir, .mantener:
            guard let marco = estado.marco else { return }
            let nuevo = ColocacionPopoverBrida.marco(tamano: panel.frame.size, ancla: marco,
                                                     pantalla: pantallaDe(ancla: marco, ventana: ventana))
            if nuevo != panel.frame { panel.setFrame(nuevo, display: true) }
        }
    }

    /// Área útil de la pantalla donde cae el ancla (la de la ventana si no hay ninguna).
    private func pantallaDe(ancla: CGRect, ventana: NSWindow) -> CGRect {
        (NSScreen.screens.first { $0.frame.intersects(ancla) } ?? ventana.screen ?? NSScreen.main)?
            .visibleFrame ?? ventana.frame
    }

    /// Cierra el popover. `avisar` solo cuando lo cierra el entorno; el cierre que pide el propio
    /// disparador no avisa, porque ya tiene su estado.
    func cerrar(animar: Bool = true, avisar: Bool = false) {
        monitores?.detener()
        monitores = nil
        guard estaAbierto else { return }
        estaAbierto = false
        abridoPorTeclado = false
        if Self.abierto === self { Self.abierto = nil }
        if let panel {
            AparicionPanelBrida.ocultar(panel, enSeco: !animar || MovimientoBrida.desdeTeclado) { [weak self] in
                // Se pudo volver a abrir mientras se iba.
                guard self?.estaAbierto != true else { return }
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
        }
        if avisar { alCerrarPorEntorno?() }
    }

    /// Esc cierra; un clic fuera también (y no llega a la ventana, como en el menú del sistema).
    /// Tab y Mayúsculas+Tab los recorre el bucle de foco nativo del panel; un clic o la rueda
    /// dentro del panel los recibe su contenido. Acceso interno para las pruebas.
    func alEvento(_ evento: NSEvent) -> Bool {
        guard estaAbierto, let panel else { return true }
        if evento.type == .keyDown {
            guard evento.keyCode == 53 else { return true }
            let devolverFoco = abridoPorTeclado
            cerrar(avisar: true)
            if devolverFoco { devolverFocoAlDisparador() }
            return false
        }
        guard evento.window !== panel else { return true }
        switch evento.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            cerrar(animar: false, avisar: true)
            return false
        case .scrollWheel:
            cerrar(animar: false, avisar: true)
            return true
        default:
            return true
        }
    }

    /// Escape devuelve el foco al disparador: primero se hace clave de nuevo la
    /// ventana madre y después el modificador enfoca su botón con `@FocusState`.
    private func devolverFocoAlDisparador() {
        if mostrarEnPantalla { ventanaDisparadora?.makeKeyAndOrderFront(nil) }
        alCerrarPorTeclado?()
    }

    private func crearPanel() -> PanelFocoFlotanteBrida {
        let panel = PanelFocoFlotanteBrida.crearFoco(sinCaptura: ArgumentosCaptura.valor("menu-abierto") == nil)
        let anfitrion = NSHostingView(rootView: AnyView(EmptyView()))
        anfitrion.sizingOptions = []
        anfitrion.translatesAutoresizingMaskIntoConstraints = true
        anfitrion.autoresizingMask = [.width, .height]
        anfitrion.wantsLayer = true
        anfitrion.layer?.backgroundColor = .clear
        panel.contentView = anfitrion
        panel.initialFirstResponder = anfitrion
        self.panel = panel
        self.anfitrion = anfitrion
        return panel
    }
}

/// Actualiza el contenido de un popover abierto cada vez que el disparador cambia de estado.
struct PuenteControladorPopoverBrida: NSViewRepresentable {
    let controlador: PopoverFlotanteBrida
    let contenido: AnyView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        controlador.actualizarContenido(contenido)
    }
}
