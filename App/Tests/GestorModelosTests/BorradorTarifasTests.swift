//
//  R6-24BorradorTarifasTests.swift — «Aplicar» y errores de la tabla de tarifas
//
import Foundation
import Testing
@testable import GestorModelos

@Suite("Borrador de tarifas y botón Aplicar", .serialized, .estadoDePruebaPropio)
@MainActor
struct BorradorTarifasTests {
    @Test("Una vigencia inválida deja Aplicar bloqueado, señala el campo y no cambia la tarifa")
    func vigenciaInvalidaBloqueaAplicar() {
        var borrador = BorradorTarifasUso(tarifas: ServicioComparable.todos[0].tarifa)
        borrador.vigencia = "xx04/12/2026" // lo que queda al escribir sobre el campo

        #expect(borrador.errores[.vigencia] != nil)
        #expect(borrador.puedeAplicar == false)

        #expect(borrador.tarifa == nil)
    }

    @Test("Un borrador nacido de la tarifa vigente no muestra errores y puede aplicarse")
    func borradorInicialSinErrores() {
        let borrador = BorradorTarifasUso(tarifas: ServicioComparable.todos[0].tarifa)

        #expect(borrador.errores.isEmpty)
        #expect(borrador.puedeAplicar)
        #expect(borrador.tarifa?.cachePorMillon == ServicioComparable.todos[0].tarifa.cachePorMillon)
        #expect(!BorradorTarifasUso(tarifas: nil).puedeAplicar, "en blanco no hay nada que aplicar")
    }

    @Test("Vigencia: solo fechas completas y exactas son válidas; cadenas con prefijo, sufijo, día imposible o vacía fallan")
    func vigenciaEstrictaCadenaCompleta() {
        for invalida in ["xx04/12/2026", "04/12/2026xx", "31/02/2026", ""] {
            #expect(TarifasUso.normalizarFecha(invalida) == nil, "debe rechazar «\(invalida)»")
        }
        #expect(TarifasUso.normalizarFecha("04/12/2026") == "2026-12-04")
    }
}
