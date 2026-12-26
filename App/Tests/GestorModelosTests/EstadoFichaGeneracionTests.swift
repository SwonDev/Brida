import Testing
@testable import GestorModelos

@Suite("Estado de la ficha de una generación", .estadoDePruebaPropio)
struct EstadoFichaGeneracionTests {
    @Test("Un fallo de carga sin generación muestra el error accionable, no «Sin dato»")
    func falloDeCargaSinGeneracionMuestraError() {
        let estado = EstadoFichaGeneracion.resolver(hayGeneracion: false,
                                                    motivoError: "La fuente no respondió")
        #expect(estado == .error("La fuente no respondió"))
        #expect(EstadoFichaGeneracion.etiqueta(estado: nil, motivoError: "La fuente no respondió") == "Error")
        #expect(EstadoFichaGeneracion.icono(paraEstado: "Error") == .error)
    }

    @Test("Sin generación ni motivo no hay datos que mostrar")
    func sinGeneracionNiMotivo() {
        #expect(EstadoFichaGeneracion.resolver(hayGeneracion: false, motivoError: nil) == .sinDatos)
        #expect(EstadoFichaGeneracion.etiqueta(estado: nil, motivoError: nil) == "Sin dato")
        #expect(EstadoFichaGeneracion.icono(paraEstado: "Sin dato") == .enCurso)
    }

    @Test("Una generación cargada va a «Detalles» aunque quede un motivo viejo")
    func generacionCargadaSiempreDatos() {
        #expect(EstadoFichaGeneracion.resolver(hayGeneracion: true, motivoError: "viejo") == .datos)
        #expect(EstadoFichaGeneracion.resolver(hayGeneracion: true, motivoError: nil) == .datos)
    }

    @Test("Una generación completada conserva su estado e icono de éxito")
    func generacionCompletada() {
        #expect(EstadoFichaGeneracion.etiqueta(estado: "completado", motivoError: nil) == "completado")
        #expect(EstadoFichaGeneracion.icono(paraEstado: "completado") == .aplicado)
    }
}
