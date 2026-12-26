//
//  AparicionPanelBrida.swift — cómo aparecen y se van los paneles propios
//
//  Menús, popovers y ayudas viven en ventanas aparte. Salen de donde se pidieron: crecen un poco desde
//  el borde que toca su disparador mientras se funden, y se van más deprisa, sin moverse. Responden al
//  teclado desde el primer instante y cerrar a media entrada sigue desde donde estaba.
//

import AppKit
import GestorModelosCore
import QuartzCore

@MainActor
enum AparicionPanelBrida {
    /// Nada sale de la nada: empieza casi a su tamaño.
    static let escalaInicial: CGFloat = 0.96
    private static let clave = "brida.aparicion"

    /// Punto del panel que se queda quieto, en fracciones de su tamaño y con el origen abajo. Es la
    /// proyección del centro del disparador sobre el borde más cercano.
    static func punto(panel: CGRect, ancla: CGRect) -> CGPoint {
        guard panel.width > 0, panel.height > 0 else { return CGPoint(x: 0.5, y: 1) }
        let x = min(1, max(0, (ancla.midX - panel.minX) / panel.width))
        let debajo = panel.midY <= ancla.midY
        return CGPoint(x: x, y: debajo ? 1 : 0)
    }

    /// Escala alrededor de `punto` para una capa cuyo punto de anclaje es `anclaje`.
    static func transformacion(escala: CGFloat, punto: CGPoint, tamano: CGSize, anclaje: CGPoint) -> CATransform3D {
        let x = (punto.x - anclaje.x) * tamano.width, y = (punto.y - anclaje.y) * tamano.height
        return CATransform3DConcat(
            CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), CATransform3DMakeScale(escala, escala, 1)),
            CATransform3DMakeTranslation(x, y, 0))
    }

    /// Se llama con el panel ya colocado y justo antes de ponerlo en pantalla.
    static func preparar(_ panel: NSWindow, enSeco: Bool = false) {
        panel.alphaValue = enSeco || MovimientoActivo.reducirAhora ? 1 : 0
    }

    /// Con el panel ya en pantalla.
    static func mostrar(_ panel: NSWindow, ancla: CGRect?, enSeco: Bool = false) {
        guard !enSeco, !MovimientoActivo.reducirAhora else { panel.alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { contexto in
            contexto.duration = MovimientoBrida.rapido
            contexto.timingFunction = MovimientoBrida.caracter.curvaCapas
            panel.animator().alphaValue = 1
        }
        guard let ancla, let contenido = panel.contentView else { return }
        contenido.wantsLayer = true
        guard let capa = contenido.layer else { return }
        var punto = punto(panel: panel.frame, ancla: ancla)
        if capa.contentsAreFlipped() { punto.y = 1 - punto.y }
        let crece = CABasicAnimation(keyPath: "transform")
        crece.fromValue = transformacion(escala: escalaInicial, punto: punto, tamano: capa.bounds.size, anclaje: capa.anchorPoint)
        crece.toValue = CATransform3DIdentity
        crece.duration = MovimientoBrida.estandar
        crece.timingFunction = MovimientoBrida.caracter.curvaCapas
        capa.add(crece, forKey: clave)
    }

    /// `alAcabar` lo retira de la pantalla; no se llama antes de que deje de verse.
    static func ocultar(_ panel: NSWindow, enSeco: Bool = false, alAcabar: @escaping @MainActor () -> Void) {
        guard !enSeco, !MovimientoActivo.reducirAhora else { alAcabar(); return }
        NSAnimationContext.runAnimationGroup({ contexto in
            contexto.duration = MovimientoBrida.salida
            contexto.timingFunction = MovimientoBrida.caracter.curvaCapas
            panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { alAcabar() } })
    }
}
