//
//  FocoALaVista.swift — el control que recibe el foco se ve
//
//  Ni SwiftUI ni AppKit desplazan un `ScrollView` cuando Tab llega a un control que queda más abajo del
//  borde o detrás de una franja fija: el foco desaparece y Espacio pulsa algo que no se está viendo. Aquí se
//  vigila el foco de cada ventana y se desplaza lo justo para enseñar el control.
//

import AppKit
import ObjectiveC

@MainActor
final class FocoALaVista {
    private static var clave: UInt8 = 0
    /// Aire entre el control y el borde: el aro de foco se dibuja por fuera, y el borde se funde.
    nonisolated static let margen: CGFloat = FundidoBordesBrida.largo
    /// Lo que puede asomar por fuera sin contar como tapado: el redondeo de una fila a ras del borde.
    nonisolated static let tolerancia: CGFloat = 1

    /// Cuándo se vuelve a mirar después de un salto (ms).
    private static let miradas = [16, 50, 100, 200, 400]

    private var observacion: NSKeyValueObservation?
    /// La última página en la que se miró el foco y su alto de entonces.
    private weak var pagina: NSScrollView?
    private var alto: CGFloat = 0

    /// Un solo vigilante por ventana, que dura lo que ella.
    static func vigilar(_ ventana: NSWindow, evento: @escaping @MainActor () -> NSEvent? = { NSApp.currentEvent }) {
        guard objc_getAssociatedObject(ventana, &clave) == nil else { return }
        objc_setAssociatedObject(ventana, &clave, FocoALaVista(ventana, evento: evento), .OBJC_ASSOCIATION_RETAIN)
    }

    private init(_ ventana: NSWindow, evento: @escaping @MainActor () -> NSEvent?) {
        observacion = ventana.observe(\.firstResponder) { [weak self] ventana, _ in
            MainActor.assumeIsolated { self?.ensenar(en: ventana, evento: evento) }
        }
    }

    /// Solo el teclado mueve la página. El último evento dura hasta el siguiente, así que con el ratón, la rueda o una
    /// hoja que devuelve el foco al cerrarse no hay salto. Sin ningún evento todavía, nadie se ha desplazado a mano.
    private static func vieneDelTeclado(_ evento: NSEvent?) -> Bool {
        switch evento?.type {
        case nil, .keyDown, .keyUp, .flagsChanged: true
        default: false
        }
    }

    /// Una página perezosa solo calcula la altura de lo que enseña: al llegar lejos recoloca lo de alrededor, y los
    /// paneles que aparecen cargan sus datos y crecen. Si hubo salto, se vuelve a mirar unas cuantas veces más.
    private func ensenar(en ventana: NSWindow, evento: @escaping @MainActor () -> NSEvent?) {
        guard Self.vieneDelTeclado(evento()), !NavegacionFilasBrida.colocaElFoco else { return }
        let enfocado = ventana.firstResponder
        // Nunca en el acto: la sección puede estar recolocándose por el mismo cambio de foco.
        _ = Task { [weak self, weak ventana, weak enfocado] in
            /// Si se ha movido algo; `nil` cuando ya no hay nada que enseñar o la persona ha pasado a otra cosa.
            @MainActor func mirar() -> Bool? {
                guard let self, let ventana, let enfocado, ventana.firstResponder === enfocado, Self.vieneDelTeclado(evento()),
                      let vista = Self.control(con: enfocado), let scroll = vista.enclosingScrollView else { return nil }
                ventana.layoutIfNeeded()
                self.ponerAlDia(vista, en: scroll, de: ventana)
                // Lo que aún no se ha recolocado puede no dejar llegar todavía: se vuelve a mirar igual que si hubiera habido salto.
                return Self.mostrar(vista) || !Self.seVe(vista, en: scroll)
            }
            guard mirar() == true else { return }
            for espera in Self.miradas {
                try await Task.sleep(for: .milliseconds(espera))
                if mirar() == nil { return }
            }
        }
    }

    /// Cuando la página cambia de alto, SwiftUI deja la vista que recibe el foco donde estaba su control hasta que se
    /// rehace el recorrido de Tab. Rehacerlo ordena por posición, y en una página desplazada mezclaría sus controles con
    /// los que hay detrás: si siguen siendo los mismos, se quedan en el orden que tenían.
    private func ponerAlDia(_ vista: NSView, en scroll: NSScrollView, de ventana: NSWindow) {
        let actual = scroll.documentView?.frame.height ?? 0
        defer { (pagina, alto) = (scroll, actual) }
        guard pagina === scroll, actual != alto else { return }
        let orden = Self.recorrido(desde: vista)
        ventana.recalculateKeyViewLoop()
        guard Set(orden) == Set(Self.recorrido(desde: vista)) else { return }
        for (control, siguiente) in zip(orden, orden.dropFirst() + orden.prefix(1)) { control.nextKeyView = siguiente }
    }

    /// Las vistas por las que pasa Tab, en orden, desde `vista` hasta volver a ella.
    private static func recorrido(desde vista: NSView) -> [NSView] {
        var vistos: Set<NSView> = []
        return Array(sequence(first: vista, next: \.nextKeyView).prefix { vistos.insert($0).inserted })
    }

    /// Mientras se escribe, el foco es del editor compartido de la ventana y no del campo.
    private static func control(con respondedor: NSResponder?) -> NSView? {
        if let editor = respondedor as? NSTextView, editor.isFieldEditor { return editor.delegate as? NSView }
        return respondedor as? NSView
    }

    /// De dentro afuera: una fila horizontal puede ir dentro del desplazamiento de la sección. Hacia fuera cuenta solo
    /// la parte del control que deja ver el de dentro. Devuelve si algo se ha movido.
    @discardableResult
    static func mostrar(_ vista: NSView) -> Bool {
        var movido = false
        var base = vista
        var marco = vista.bounds
        var actual = vista.enclosingScrollView
        while let scroll = actual {
            if desplazar(scroll, hasta: base.convert(marco, to: scroll.contentView)) { movido = true }
            let asoma = base.convert(marco, to: scroll.contentView).intersection(zonaVisible(de: scroll))
            if !asoma.isEmpty { (base, marco) = (scroll.contentView, asoma) }
            actual = scroll.enclosingScrollView
        }
        return movido
    }

    private static func seVe(_ vista: NSView, en scroll: NSScrollView) -> Bool {
        let marco = vista.convert(vista.bounds, to: scroll.contentView)
        let visible = zonaVisible(de: scroll).insetBy(dx: -tolerancia, dy: -tolerancia)
        return visible.contains(marco) || marco.height > visible.height || marco.width > visible.width
    }

    /// `marco` va en las coordenadas del recorte de `scroll`.
    private static func desplazar(_ scroll: NSScrollView, hasta marco: NSRect) -> Bool {
        let recorte = scroll.contentView
        guard let documento = scroll.documentView else { return false }
        let visible = zonaVisible(de: scroll)
        let contenido = documento.convert(documento.bounds, to: recorte)
        let salto = NSPoint(
            x: desplazamiento(de: marco.minX...marco.maxX, en: visible.minX...visible.maxX, contenido: contenido.minX...contenido.maxX),
            y: desplazamiento(de: marco.minY...marco.maxY, en: visible.minY...visible.maxY, contenido: contenido.minY...contenido.maxY))
        guard salto != .zero else { return false }
        recorte.scroll(to: NSPoint(x: recorte.bounds.minX + salto.x, y: recorte.bounds.minY + salto.y))
        scroll.reflectScrolledClipView(recorte)
        return true
    }

    /// Lo que se ve del contenido, en sus coordenadas: sin lo que tapan las franjas fijas.
    static func zonaVisible(de scroll: NSScrollView) -> NSRect {
        let recorte = scroll.contentView
        let margenes = scroll.contentInsets
        var zona = recorte.bounds
        zona.origin.x += margenes.left
        zona.size.width = max(0, zona.width - margenes.left - margenes.right)
        zona.origin.y += recorte.isFlipped ? margenes.top : margenes.bottom
        zona.size.height = max(0, zona.height - margenes.top - margenes.bottom)
        return zona
    }

    /// Cuánto hay que moverse en un eje para ver `tramo` entero; cero si ya se ve o si no cabe y asoma.
    nonisolated static func desplazamiento(de tramo: ClosedRange<CGFloat>, en visible: ClosedRange<CGFloat>,
                                           contenido: ClosedRange<CGFloat>) -> CGFloat {
        let largo = visible.upperBound - visible.lowerBound
        guard largo > 0, tramo.lowerBound < visible.lowerBound - tolerancia || tramo.upperBound > visible.upperBound + tolerancia
        else { return 0 }
        let cabe = tramo.upperBound - tramo.lowerBound <= largo
        if !cabe, tramo.overlaps(visible) { return 0 }
        let porArriba = tramo.lowerBound < visible.lowerBound || !cabe
        let salto = porArriba ? tramo.lowerBound - margen - visible.lowerBound : tramo.upperBound + margen - visible.upperBound
        // Sin pasar de los extremos del contenido.
        let minimo = min(0, contenido.lowerBound - visible.lowerBound)
        let maximo = max(0, contenido.upperBound - visible.upperBound)
        return min(max(salto, minimo), maximo)
    }
}
