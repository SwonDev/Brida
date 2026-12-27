//
//  BarrasDesplazamientoBrida.swift — barras de desplazamiento propias
//
//  Cada `ScrollView` de SwiftUI en macOS es un `NSScrollView` con su
//  `NSScroller`. `.barrasBrida()` sustituye ese scroller por `ScrollerBrida`,
//  que conserva todo el comportamiento de AppKit (arrastrar el indicador,
//  clic en la pista según el ajuste del sistema, rol AXScrollBar para
//  VoiceOver y el estilo que pide «Mostrar barras de desplazamiento») y solo
//  cambia el dibujo: un rectángulo fino y recto en `lineaFuerte`, que pasa a
//  `textoSecundario` con el puntero encima o al arrastrar.
//
//  Por qué una capa propia y no `drawKnob`: con el estilo superpuesto, AppKit
//  dibuja el indicador en capas internas cuya opacidad no sigue a un
//  `drawKnob` personalizado (no se veía nunca). La barra es una `CALayer`
//  que se recoloca al cambiar el valor y se desvanece sola; no hay
//  temporizadores ni estado de SwiftUI por fotograma, y en reposo no cuesta
//  nada.
//
//  Las barras van siempre por encima del contenido, también con «Mostrar
//  siempre» (lo de fábrica con un ratón): la clásica del sistema le quitaría
//  17 puntos al contenido un instante después de colocarlo, y las cabeceras
//  fijas, que están fuera del `ScrollView`, dejarían de cuadrar con sus filas.
//  Por eso SwiftUI no pone las suyas (`.never`) y las pone el instalador.
//
//  Uso: `.barrasBrida()` va DIRECTAMENTE sobre el `ScrollView`, sin `padding`
//  ni `frame` en medio: el instalador busca el `NSScrollView` con su mismo
//  marco en la ventana.
//

import AppKit
import GestorModelosCore
import SwiftUI

extension View {
    /// Sustituye las barras del sistema por las de Brida en el `ScrollView`
    /// al que se aplica. Debe ir directamente sobre el `ScrollView`.
    func barrasBrida() -> some View {
        scrollIndicators(.never).background(InstaladorBarrasBrida())
    }

    /// Para una lista que llega de borde a borde dentro de una hoja o de un panel: la barra corre por el margen que
    /// ya hay alrededor, no por encima de los botones de la derecha. El contenido no se estrecha. Pide que el
    /// contenedor deje al menos `barraEnMargen` a la derecha.
    func barrasEnMargenBrida() -> some View {
        contentMargins(.trailing, ScrollerBrida.barraEnMargen, for: .scrollContent)
            .scrollIndicators(.never)
            .background(InstaladorBarrasBrida(enMargen: true))
            .padding(.trailing, -ScrollerBrida.barraEnMargen)
    }
}

// MARK: - Scroller

final class ScrollerBrida: NSScroller {
    /// Grosor visible de la barra en reposo y con el puntero encima.
    static let grosorReposo: CGFloat = 3
    static let grosorEncima: CGFloat = 5
    /// Ancho de la zona que recibe el puntero (estrecho: la barra es fina).
    static let anchoZona: CGFloat = 11
    /// Lo que sale hacia el margen la barra de una lista de borde a borde: su zona y un respiro.
    static let barraEnMargen: CGFloat = 10
    /// Tiempo visible tras el último desplazamiento con «al desplazar».
    static let permanencia: TimeInterval = 1.0

    /// Capturas: `--barras=visibles` deja la barra fija para poder fotografiarla.
    static let forzarVisibles = ArgumentosCaptura.valor("barras") == "visibles"

    private let barra = CALayer()
    private let reglaPista = CALayer()
    /// La línea que separa la barra del contenido con «Mostrar siempre».
    var reglaVisible: Bool { reglaPista.opacity > 0 }
    /// La barra corre por el margen de una hoja o de un panel (`barrasEnMargenBrida()`).
    var enMargen = false { didSet { if enMargen != oldValue { colocar() } } }
    private var encima = false
    private var arrastrando = false
    private var visible = false
    private var ocultar: DispatchWorkItem?
    private var zona: NSTrackingArea?
    private var esVertical: Bool { bounds.height >= bounds.width }

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .scrollBar }
    override func accessibilityLabel() -> String? {
        esVertical ? TextosZona02d.t("scroll.barra-de-desplazamiento-vertical") : TextosZona02d.t("scroll.barra-de-desplazamiento-horizontal")
    }
    override func accessibilityHelp() -> String? {
        TextosZona02d.t("scroll.indica-la-posicion-del-contenido-puedes")
    }
    /// VoiceOver anuncia el porcentaje del recorrido, no solo el rol.
    override func accessibilityValue() -> Any? {
        Int((min(1, max(0, doubleValue)) * 100).rounded())
    }

    /// Zona del indicador y de la pista a partir de la geometría que AppKit
    /// entrega para el arrastre y el clic (`rect(for: .knob)` y `rect(for:
    /// .knobSlot)`). No se usa `testPart(_:)`: solo responde dentro del bucle
    /// de seguimiento de un `NSEvent` real. Estas funciones son puras y
    /// permiten comprobar que el indicador es una zona propia, arrastrable, y
    /// que el resto es pista para el clic.
    func esIndicador(_ punto: NSPoint) -> Bool { rect(for: .knob).contains(punto) }
    func esPista(_ punto: NSPoint) -> Bool {
        rect(for: .knobSlot).contains(punto) && !rect(for: .knob).contains(punto)
    }
    /// Rectángulo del indicador que dibuja `colocar()` y que AppKit arrastra.
    var zonaIndicador: NSRect { rect(for: .knob) }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize,
                                      scrollerStyle: NSScroller.Style) -> CGFloat {
        anchoZona
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configurar()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurar()
    }

    private func configurar() {
        wantsLayer = true
        // Sin animaciones implícitas de posición: la barra sigue al contenido al instante.
        let sinAnimar: [String: any CAAction] = [
            "position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "backgroundColor": NSNull(),
        ]
        barra.actions = sinAnimar
        reglaPista.actions = sinAnimar
        barra.opacity = 0
        reglaPista.opacity = 0
        barra.zPosition = 100
        reglaPista.zPosition = 99
    }

    // MARK: Dibujo propio (AppKit no pinta nada)

    override func drawKnob() {}
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func draw(_ dirtyRect: NSRect) {}

    /// «Siempre» en el sistema (o capturas): la barra no se oculta.
    private var siempreVisible: Bool {
        scrollerStyle == .legacy || Self.preferredScrollerStyle == .legacy || Self.forzarVisibles
    }

    /// Se puede pulsar aunque no se esté desplazando: la barra está siempre a la vista.
    var siemprePulsable: Bool { siempreVisible && hayRecorrido && !isHidden }

    /// Hay algo que desplazar (si todo cabe, no se dibuja nada).
    private var hayRecorrido: Bool { isEnabled && knobProportion > 0 && knobProportion < 1 }

    override var doubleValue: Double {
        didSet {
            if oldValue != doubleValue { mostrarUnMomento() }
            colocar()
        }
    }

    override var knobProportion: CGFloat {
        didSet { colocar() }
    }

    override var scrollerStyle: NSScroller.Style {
        didSet { colocar() }
    }

    override func layout() {
        super.layout()
        colocar()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        colocar()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorear()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        colocar()
    }

    /// Recoloca la barra sobre el indicador que calcula AppKit.
    func colocar() {
        guard let capa = layer else { return }
        if barra.superlayer !== capa {
            capa.addSublayer(reglaPista)
            capa.addSublayer(barra)
            colorear()
        }
        let vertical = esVertical
        let grosor = (encima || arrastrando) ? Self.grosorEncima : Self.grosorReposo
        let indicador = rect(for: .knob)
        let margen: CGFloat = 2
        if vertical {
            barra.frame = CGRect(x: bounds.maxX - margen - grosor, y: indicador.minY,
                                 width: grosor, height: indicador.height)
            reglaPista.frame = CGRect(x: bounds.minX, y: bounds.minY, width: 1, height: bounds.height)
        } else {
            barra.frame = CGRect(x: indicador.minX, y: bounds.maxY - margen - grosor,
                                 width: indicador.width, height: grosor)
            reglaPista.frame = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 1)
        }
        // La regla de la pista solo existe con «Siempre»: separa la barra del contenido. En el margen ya separa el
        // aire, y la regla rozaría los botones de la derecha.
        reglaPista.opacity = siempreVisible && hayRecorrido && !enMargen ? 1 : 0
        if !hayRecorrido {
            barra.opacity = 0
        } else if siempreVisible || encima || arrastrando {
            barra.opacity = 1
        } else if !visible {
            barra.opacity = 0
        }
    }

    func colorear() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = (encima || arrastrando) ? ColoresBarraBrida.activa : ColoresBarraBrida.reposo
            barra.backgroundColor = color.cgColor
            reglaPista.backgroundColor = ColoresBarraBrida.pista.cgColor
        }
    }

    // MARK: Visibilidad con «al desplazar»

    private func mostrarUnMomento() {
        guard hayRecorrido else { return }
        visible = true
        animarOpacidad(1, duracion: MovimientoBrida.rapido)
        programarOcultacion()
    }

    private func programarOcultacion() {
        ocultar?.cancel()
        guard !siempreVisible else { return }
        let tarea = DispatchWorkItem { [weak self] in
            guard let self, !self.encima, !self.arrastrando else { return }
            self.visible = false
            self.animarOpacidad(0, duracion: MovimientoBrida.salida)
        }
        ocultar = tarea
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.permanencia, execute: tarea)
    }

    private func animarOpacidad(_ valor: Float, duracion: CFTimeInterval) {
        guard barra.opacity != valor else { return }
        let animacion = CABasicAnimation(keyPath: "opacity")
        animacion.fromValue = barra.presentation()?.opacity ?? barra.opacity
        animacion.toValue = valor
        // Es un fundido: con Reducir movimiento se conserva, corto (MovimientoBrida.fundido).
        animacion.duration = MovimientoActivo.reducirAhora
            ? min(duracion, MovimientoBrida.rapido) : duracion
        barra.opacity = valor
        barra.add(animacion, forKey: "opacity")
    }

    // MARK: Puntero y arrastre

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let zona { removeTrackingArea(zona) }
        let nueva = NSTrackingArea(rect: .zero,
                                   options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                   owner: self, userInfo: nil)
        addTrackingArea(nueva)
        zona = nueva
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        encima = true
        colorear()
        colocar()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        encima = false
        colorear()
        colocar()
        programarOcultacion()
    }

    override func trackKnob(with event: NSEvent) {
        arrastrando = true
        colorear()
        colocar()
        super.trackKnob(with: event)
        arrastrando = false
        colorear()
        colocar()
        programarOcultacion()
    }
}

/// Colores de la barra; salen de los tokens de `Estilo` (claro/oscuro dinámicos).
enum ColoresBarraBrida {
    static var reposo: NSColor { NSColor(Estilo.lineaFuerte) }
    static var activa: NSColor { NSColor(Estilo.textoSecundario) }
    static var pista: NSColor { NSColor(Estilo.linea) }
}

// MARK: - Instalador

/// Vista hermana del `ScrollView` (va en su `background`) que localiza el
/// `NSScrollView` con el mismo marco y le pone `ScrollerBrida`.
struct InstaladorBarrasBrida: NSViewRepresentable {
    var enMargen = false

    func makeNSView(context: Context) -> Sonda { Sonda() }
    func updateNSView(_ nsView: Sonda, context: Context) {
        // Leerlo aquí hace que SwiftUI vuelva a llamar cuando cambia el estilo.
        nsView.estilo = TemaActivo.compartido.pintado
        nsView.enMargen = enMargen
        nsView.programarInstalacion()
    }

    final class Sonda: NSView {
        private weak var destino: NSScrollView?
        private var instalacionPendiente = false
        var estilo: AspectoBrida?
        var enMargen = false
        private var estiloPintado: AspectoBrida?

        override init(frame: NSRect) {
            super.init(frame: frame)
            // Al cambiar «Mostrar barras de desplazamiento», AppKit devuelve a cada `NSScrollView` el estilo del sistema.
            NotificationCenter.default.addObserver(self, selector: #selector(programarInstalacion),
                                                   name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func isAccessibilityElement() -> Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { FocoALaVista.vigilar(window) }
            programarInstalacion()
        }

        override func layout() {
            super.layout()
            // Cambiar los scrollers dentro de layout puede pedir otro layout
            // síncrono a AppKit y provocar layoutSubtreeIfNeeded reentrante.
            programarInstalacion()
        }

        @objc func programarInstalacion() {
            guard !instalacionPendiente else { return }
            instalacionPendiente = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.instalacionPendiente = false
                self.instalar()
            }
        }

        func instalar() {
            guard window != nil else { return }
            if destino == nil || destino?.window !== window { destino = localizar() }
            guard let destino else { return }
            // SwiftUI no ha puesto ninguna: se ofrecen las dos y AppKit esconde la del eje que no se desplaza.
            if !destino.hasVerticalScroller || !destino.hasHorizontalScroller {
                destino.autohidesScrollers = true
                destino.hasVerticalScroller = true
                destino.hasHorizontalScroller = true
            }
            InstaladorBarrasBrida.aplicar(a: destino)
            (destino.verticalScroller as? ScrollerBrida)?.enMargen = enMargen
            FundidoBordesBrida.aplicar(a: destino)
            guard estilo != estiloPintado else { return }
            estiloPintado = estilo
            for barra in [destino.verticalScroller, destino.horizontalScroller] { (barra as? ScrollerBrida)?.colorear() }
        }

        /// Busca, entre los parientes cercanos, el `NSScrollView` que ocupa el mismo
        /// rectángulo en la ventana. Con una franja fija encima (`safeAreaInset`), el
        /// `NSScrollView` sigue por debajo de ella y la diferencia es su margen.
        private func localizar() -> NSScrollView? {
            guard let anfitrion = superview, let padre = anfitrion.superview else { return nil }
            let mio = convert(bounds, to: nil)
            func buscar(_ vista: NSView, salvo: NSView, profundidad: Int = 0, hasta: Int = 3) -> NSScrollView? {
                if let scroll = vista as? NSScrollView {
                    let entero = scroll.convert(scroll.bounds, to: nil)
                    let margenes = scroll.contentInsets
                    let sinMargenes = NSRect(x: entero.minX + margenes.left, y: entero.minY + margenes.bottom,
                                             width: entero.width - margenes.left - margenes.right,
                                             height: entero.height - margenes.top - margenes.bottom)
                    // Con `contentMargins` (barras en el margen) coincide el marco entero.
                    if [sinMargenes, entero].contains(where: { suyo in
                        abs(suyo.minX - mio.minX) < 1 && abs(suyo.minY - mio.minY) < 1
                            && abs(suyo.width - mio.width) < 1 && abs(suyo.height - mio.height) < 1
                    }) { return scroll }
                }
                guard profundidad < hasta else { return nil }
                for hija in vista.subviews where hija !== salvo {
                    if let encontrado = buscar(hija, salvo: salvo, profundidad: profundidad + 1, hasta: hasta) { return encontrado }
                }
                return nil
            }
            // Un efecto sobre el `ScrollView` lo mete en su propia vista, y entonces no son hermanos sino primos.
            var (desde, salvo) = (padre, anfitrion)
            for _ in 0..<4 {
                if let encontrado = buscar(desde, salvo: salvo) { return encontrado }
                guard let arriba = desde.superview else { return nil }
                (desde, salvo) = (arriba, desde)
            }
            // En otro sitio del árbol: el que esté justo en el mismo sitio de la ventana.
            return window?.contentView.flatMap { buscar($0, salvo: anfitrion, hasta: 40) }
        }
    }

    /// Pone `ScrollerBrida` en ambos ejes (idempotente).
    static func aplicar(a scroll: NSScrollView) {
        if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
        if !(scroll.verticalScroller is ScrollerBrida) {
            scroll.verticalScroller = ScrollerBrida()
        }
        if scroll.hasHorizontalScroller, !(scroll.horizontalScroller is ScrollerBrida) {
            scroll.horizontalScroller = ScrollerBrida()
        }
        if !scroll.subviews.contains(where: { $0 is AsaBarras }) { scroll.addSubview(AsaBarras(frame: scroll.bounds)) }
        for barra in [scroll.verticalScroller, scroll.horizontalScroller] { (barra as? ScrollerBrida)?.colocar() }
    }
}

/// Con «Mostrar siempre», lleva a la barra lo que se pulsa sobre ella: AppKit solo le da el puntero a una barra superpuesta
/// mientras se está desplazando.
final class AsaBarras: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func isAccessibilityElement() -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let scroll = superview as? NSScrollView else { return nil }
        return [scroll.verticalScroller, scroll.horizontalScroller].lazy.compactMap { $0 as? ScrollerBrida }
            .first { $0.siemprePulsable && $0.frame.contains(point) }
    }
}
