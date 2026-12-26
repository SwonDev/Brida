//
//  GestorVentanasFicha.swift — ventanas de ficha
//
//  Registra qué fichas están abiertas y persiste la lista con la restauración.
//  La apertura real la hace una vista con `openWindow`: este gestor solo decide
//  qué ventana se pide, sin abrirla por su cuenta.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class GestorVentanasFicha {
    private(set) var abiertas: [IdFichaModelo] = []
    /// Última ficha pedida: la vista con `openWindow` la consume.
    var solicitud: IdFichaModelo?
    /// Fichas abiertas dentro de la ventana principal, la última al final.
    private var enPantalla: [IdFichaModelo] = []
    /// La ficha que se está viendo: la que «Nueva ventana de ficha» saca a su propia ventana.
    var fichaALaVista: IdFichaModelo? { enPantalla.last }
    private let restauracion: RestauracionBrida
    private var restaurado = false

    init(restauracion: RestauracionBrida = .compartida) {
        self.restauracion = restauracion
    }

    func abrir(_ id: IdFichaModelo) {
        guard id.valido else { return }
        registrar(id)
        solicitud = id
    }

    func empiezaAVerse(_ id: IdFichaModelo) {
        dejaDeVerse(id)
        enPantalla.append(id)
    }

    func dejaDeVerse(_ id: IdFichaModelo) {
        enPantalla.removeAll { $0 == id }
    }

    func cerrar(_ id: IdFichaModelo) {
        guard abiertas.contains(id) else { return }
        abiertas.removeAll { $0 == id }
        restauracion.cerrarFicha(id)
        // Sin limpiar `solicitud`, reabrir la misma ficha no cambia el valor y el
        // `.onChange` del abridor no vuelve a pedir la ventana.
        if solicitud == id { solicitud = nil }
    }

    /// Carga la lista persistida. La vista abre todas las ventanas al aparecer;
    /// abrir el mismo valor dos veces solo las trae al frente.
    func restaurar() {
        guard !restaurado else { return }
        restaurado = true
        for id in restauracion.fichasAbiertas where id.valido {
            if !abiertas.contains(id) { abiertas.append(id) }
        }
    }

    private func registrar(_ id: IdFichaModelo) {
        guard !abiertas.contains(id), abiertas.count < 8 else { return }
        abiertas.append(id)
        restauracion.registrarFicha(id)
    }
}
