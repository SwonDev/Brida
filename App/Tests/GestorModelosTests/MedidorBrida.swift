//
//  MedidorBrida — mide maquetación real de SwiftUI en memoria para pruebas.
//
//  Monta la vista en un NSHostingView sin mostrarse y devuelve el tamaño resuelto.
//

import AppKit
import SwiftUI

@MainActor
final class MedidaCaja {
    var tamano: CGSize = .zero
}

@MainActor
enum MedidorBrida {
    /// La geometría no se asentó dentro del techo: la prueba falla en vez de
    /// devolver una medida a medias.
    struct ErrorSinEstabilizar: Error, CustomStringConvertible {
        let segundos: Double
        let ultima: CGSize

        var description: String {
            "MedidorBrida: la geometría no se estabilizó en \(segundos) s "
                + "(última medida \(ultima.width)×\(ultima.height))"
        }
    }

    /// Monta la vista con un ancho fijo y devuelve su tamaño resuelto. La
    /// ventana es borderless y, por omisión, no se ordena al frente: no roba el
    /// foco ni captura nada.
    /// `interior` mide la vista ANTES del marco (su ancho propio), no el marco.
    ///
    /// La espera es adaptativa: reparte y mide hasta obtener tres lecturas
    /// idénticas y distintas de cero seguidas, y exige además que la última no
    /// haya cambiado durante `estabilidad`. Así no da por final una medida que
    /// todavía va a cambiar. Si el techo se agota sin estabilizar, lanza
    /// `ErrorSinEstabilizar`: nunca devuelve una medida a medias.
    ///
    /// `ordenar` muestra la ventana sin activar la app. Solo lo usan las
    /// pruebas que cambian la geometría después del primer reparto: sin una
    /// ventana ordenada, SwiftUI no propaga esos cambios.
    static func medir<Contenido: View>(_ vista: Contenido, ancho: CGFloat,
                                       alto: CGFloat = 1400, interior: Bool = false,
                                       techo: Duration = .seconds(1),
                                       estabilidad: Duration = .milliseconds(150),
                                       ordenar: Bool = false) throws -> CGSize {
        let caja = MedidaCaja()
        let sonda: AnyView = interior
            ? AnyView(vista
                .onGeometryChange(for: CGSize.self) { $0.size } action: { caja.tamano = $0 }
                .frame(width: ancho))
            : AnyView(vista
                .frame(width: ancho)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { caja.tamano = $0 })
        let host = NSHostingView(rootView: sonda)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: ancho, height: alto),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        defer {
            ventana.contentView = nil
            if ordenar { ventana.close() }
        }
        if ordenar { ventana.orderFrontRegardless() }
        ventana.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        // Preferencias y geometría llegan tras el reparto: se dan vueltas cortas
        // hasta que la medida se repite, en vez de esperar un segundo fijo.
        let limite = ContinuousClock.now + techo
        var anterior: CGSize = .zero
        var repeticiones = 0
        var ultimoCambio = ContinuousClock.now
        while ContinuousClock.now < limite {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            host.layoutSubtreeIfNeeded()
            let actual = caja.tamano
            if actual == anterior, actual != .zero {
                repeticiones += 1
                let estable = ContinuousClock.now - ultimoCambio >= estabilidad
                if repeticiones >= 2, estable { return actual }
            } else {
                repeticiones = 0
                anterior = actual
                ultimoCambio = .now
            }
        }
        throw ErrorSinEstabilizar(
            segundos: Double(techo.components.seconds) + Double(techo.components.attoseconds) / 1e18,
            ultima: caja.tamano
        )
    }
}
