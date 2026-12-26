//
//  MuestreadorColor.swift — coger el color de un punto de la pantalla
//
//  Usa NSColorSampler, que no pide ningún permiso. Mientras la persona elige el punto, el sistema pone su cuentagotas.
//

import AppKit

@MainActor
protocol MuestreadorColor: AnyObject {
    /// Muestra el cuentagotas del sistema. `alTerminar` recibe el color o `nil` si se cancela.
    func muestrear(_ alTerminar: @escaping @MainActor (NSColor?) -> Void)
}

@MainActor
final class MuestreadorColorSistema: MuestreadorColor {
    private var muestreador: NSColorSampler?

    func muestrear(_ alTerminar: @escaping @MainActor (NSColor?) -> Void) {
        let nuevo = NSColorSampler()
        muestreador = nuevo
        nuevo.show { [weak self] color in
            // El muestreador avisa en el hilo principal.
            MainActor.assumeIsolated {
                self?.muestreador = nil
                alTerminar(color)
            }
        }
    }
}
