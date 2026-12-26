//
//  AsistenteAccesibilidadMenusTests.swift — regresión del Asistente
//

import Testing
@testable import GestorModelos

@Suite("Accesibilidad del Asistente", .estadoDePruebaPropio)
struct AsistenteAccesibilidadMenusTests {
    @Test("Los menús sin etiqueta visual anuncian su propósito y el valor por separado")
    func nombreAccesibleSinEtiquetaVisual() {
        for titulo in ["Modelo local", "Herramienta", "Modelo", "Razonamiento"] {
            #expect(EtiquetaAccesibleMenuBrida.nombre(titulo: titulo) == titulo)
            #expect(EtiquetaAccesibleMenuBrida.nombre(titulo: titulo) != "Sin elegir")
        }
        #expect(EtiquetaAccesibleMenuBrida.valor(actual: "Sin elegir") == "Sin elegir")
        #expect(EtiquetaAccesibleMenuBrida.valor(actual: "Inkling 2 Mini") == "Inkling 2 Mini")
    }
}
