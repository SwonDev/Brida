//
//  AvisoGrabacion.swift — lo que se ve en la barra de menús mientras se graba
//
//  Un punto rojo con el tiempo, siempre a la vista. Al pulsarlo se para la grabación.
//

import Foundation

@MainActor
protocol AvisoGrabacion: AnyObject {
    var alPulsar: (() -> Void)? { get set }
    func poner(_ tiempo: String?)
}

@MainActor
final class AvisoGrabacionBarra: AvisoGrabacion {
    private let elemento = ElementoAvisoBarra()
    var alPulsar: (() -> Void)? {
        get { elemento.alPulsar }
        set { elemento.alPulsar = newValue }
    }

    func poner(_ tiempo: String?) {
        guard let tiempo else { return elemento.quitar() }
        elemento.poner(tiempo, color: .systemRed, ayuda: TextosGrabar.t("grabar.aviso.ayuda"), voz: TextosGrabar.t("grabar.aviso.voz", tiempo))
    }
}
