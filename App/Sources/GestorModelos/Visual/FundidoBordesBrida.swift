//
//  FundidoBordesBrida.swift — lo que se desplaza se funde en el borde en vez de cortarse
//
//  Un texto partido por la mitad bajo una cabecera parece un fallo de pintura. Aquí el borde por el que queda contenido
//  se desvanece en 16 puntos; donde el contenido empieza o acaba, no hay fundido. Su fuerza sale de cuánto queda por ver,
//  así que aparece con el propio gesto: no hay animación ni temporizador.
//
//  Es una máscara de la capa del `NSScrollView` y no un degradado del color del fondo: detrás puede haber cristal, un
//  dibujo o cualquiera de los quince estilos. La pone `.barrasBrida()`, que llevan todos los desplazamientos de Brida.
//

import AppKit
import ObjectiveC
import SwiftUI

@MainActor
final class FundidoBordesBrida: NSObject {
    /// Lo que mide el fundido, y lo que hay que alejarse del borde para que esté entero.
    nonisolated static let largo: CGFloat = 16
    /// En algo más bajo que esto (un campo, una lista de dos filas) el fundido se comería el contenido.
    nonisolated static let minimo: CGFloat = 72

    private static var clave: UInt8 = 0
    private weak var scroll: NSScrollView?
    private let mascara = CAGradientLayer()

    /// Lo pone una vez; después solo lo pone al día.
    static func aplicar(a scroll: NSScrollView) {
        // Un editor de texto enseña la línea en la que se escribe, que está justo en el borde.
        guard !(scroll.documentView is NSText) else { return }
        if let hecho = objc_getAssociatedObject(scroll, &clave) as? FundidoBordesBrida { return hecho.poner() }
        let nuevo = FundidoBordesBrida(scroll)
        objc_setAssociatedObject(scroll, &clave, nuevo, .OBJC_ASSOCIATION_RETAIN)
        nuevo.poner()
    }

    private init(_ scroll: NSScrollView) {
        self.scroll = scroll
        super.init()
        let nada: [String: any CAAction] = ["position": NSNull(), "bounds": NSNull(), "colors": NSNull(), "locations": NSNull()]
        mascara.actions = nada
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.postsFrameChangedNotifications = true
        let centro = NotificationCenter.default
        centro.addObserver(self, selector: #selector(poner), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        centro.addObserver(self, selector: #selector(poner), name: NSView.frameDidChangeNotification, object: scroll)
        if let documento = scroll.documentView {
            documento.postsFrameChangedNotifications = true
            centro.addObserver(self, selector: #selector(poner), name: NSView.frameDidChangeNotification, object: documento)
        }
    }

    /// Cuánto se desvanece cada extremo, de 0 (nada) a 1, según lo que queda por ver a cada lado. Función pura (pruebas).
    nonisolated static func fuerza(antes: CGFloat, despues: CGFloat, visible: CGFloat) -> (antes: CGFloat, despues: CGFloat) {
        guard visible >= minimo else { return (0, 0) }
        func parte(_ queda: CGFloat) -> CGFloat { queda < 1 ? 0 : min(1, queda / largo) }
        return (parte(antes), parte(despues))
    }

    @objc private func poner() {
        guard let scroll, let capa = scroll.layer, let documento = scroll.documentView else { return }
        let recorte = scroll.contentView
        let zona = FocoALaVista.zonaVisible(de: scroll)
        let contenido = documento.convert(documento.bounds, to: recorte)
        let vertical = contenido.height > zona.height + 1
        guard vertical || contenido.width > zona.width + 1 else { return quitar(de: capa) }
        let (antes, despues) = vertical
            ? Self.fuerza(antes: zona.minY - contenido.minY, despues: contenido.maxY - zona.maxY, visible: zona.height)
            : Self.fuerza(antes: zona.minX - contenido.minX, despues: contenido.maxX - zona.maxX, visible: zona.width)
        guard antes > 0 || despues > 0 else { return quitar(de: capa) }

        // La zona a la vista, en la capa del `NSScrollView`: una lista con cabecera fija empieza más abajo.
        let marco = capa.bounds
        let vista = scroll.convert(zona, from: recorte)
        let arriba = scroll.isFlipped ? vista.minY : marco.height - vista.maxY
        let (inicio, fin, total) = vertical ? (arriba, arriba + vista.height, marco.height) : (vista.minX, vista.maxX, marco.width)
        guard total > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mascara.frame = marco
        let arribaEnCero = capa.contentsAreFlipped()
        mascara.startPoint = vertical ? CGPoint(x: 0.5, y: arribaEnCero ? 0 : 1) : CGPoint(x: 0, y: 0.5)
        mascara.endPoint = vertical ? CGPoint(x: 0.5, y: arribaEnCero ? 1 : 0) : CGPoint(x: 1, y: 0.5)
        let lleno = NSColor.black.cgColor
        let primero = NSColor.black.withAlphaComponent(1 - antes).cgColor
        let ultimo = NSColor.black.withAlphaComponent(1 - despues).cgColor
        // Fuera de la zona a la vista (la cabecera de una tabla) no se desvanece nada.
        mascara.colors = [lleno, lleno, primero, lleno, lleno, ultimo, lleno, lleno]
        mascara.locations = [0, inicio, inicio, inicio + Self.largo, fin - Self.largo, fin, fin, total]
            .map { NSNumber(value: Double(min(max($0 / total, 0), 1))) }
        if capa.mask !== mascara { capa.mask = mascara }
        CATransaction.commit()
    }

    private func quitar(de capa: CALayer) {
        if capa.mask === mascara { capa.mask = nil }
    }
}
