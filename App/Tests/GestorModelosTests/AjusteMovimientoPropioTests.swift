//
//  AjusteMovimientoPropioTests.swift — cambiar el movimiento en una prueba no mueve a las demás
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("El ajuste de una prueba no sale de ella", .estadoDePruebaPropio)
struct AjusteMovimientoPropioTests {
    /// Crear unas preferencias publica su movimiento para toda la app: en pruebas, solo para la que las crea.
    @Test("Unas preferencias de prueba no mueven a las que corren a la vez")
    func propio() async {
        PreferenciasApp(defaults: DefaultsDePrueba.nuevo()).movimiento = .completo
        #expect(!MovimientoActivo.reducirAhora)
        PreferenciasApp(defaults: DefaultsDePrueba.nuevo()).movimiento = .reducido
        #expect(MovimientoActivo.reducirAhora)
        let fuera = await Task.detached { await MainActor.run { MovimientoActivo.compartido === MovimientoActivo.dePrueba } }.value
        let dentro = MovimientoActivo.compartido === MovimientoActivo.dePrueba
        #expect(dentro && !fuera)
    }
}
