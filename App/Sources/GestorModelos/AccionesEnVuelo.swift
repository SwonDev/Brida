//
//  AccionesEnVuelo.swift — el freno común al segundo clic
//
//  Va en el almacén y no en el botón: así también frena al menú contextual, al teclado, a VoiceOver
//  y a los avisos del sistema, que llegan a la misma orden por otro camino.
//

import Observation

@Observable
@MainActor
final class AccionesEnVuelo {
    private var claves: Set<String> = []

    /// Para apagar el botón mientras dura lo que ha pedido.
    func enVuelo(_ clave: String) -> Bool { claves.contains(clave) }

    /// Mientras una acción con esa clave no acaba, otra con la misma no empieza.
    func unaVez(_ clave: String, _ accion: @MainActor () async -> Void) async {
        guard claves.insert(clave).inserted else { return }
        defer { claves.remove(clave) }
        await accion()
    }
}
