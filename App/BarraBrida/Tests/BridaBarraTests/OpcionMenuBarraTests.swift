import Foundation
import Testing
@testable import BarraBrida

/// La marca de una opción de menú es su `Toggle`: tiene que seguir al modelo
/// (activada solo la que coincide con el valor actual) y, al pulsarla, avisar
/// sin cambiar nada por su cuenta.
@Suite("Marca de las opciones de menú", .estadoDePruebaPropio)
struct OpcionMenuBarraTests {
    @Test("La marca sigue el estado actual del modelo")
    @MainActor
    func marcaSigueElEstado() {
        let marcada = OpcionMenuBarra(titulo: "Medio", activo: true) {}
        let libre = OpcionMenuBarra(titulo: "Alto", activo: false) {}
        #expect(marcada.estado.wrappedValue)
        #expect(!libre.estado.wrappedValue)
    }

    @Test("Pulsar avisa una vez y no cambia la marca por su cuenta")
    @MainActor
    func pulsarAvisaSinCambiarLaMarca() {
        var avisos = 0
        let opcion = OpcionMenuBarra(titulo: "Medio", activo: true) { avisos += 1 }
        opcion.estado.wrappedValue = false
        #expect(avisos == 1)
        #expect(opcion.estado.wrappedValue, "la marca la fija el modelo, no el clic")
    }
}
