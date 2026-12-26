//
//  PresentacionMetadatosFichaTests — metadatos visibles en la ficha
//
//  Comprueba que la ficha no inventa licencia ni cuantización, que recorta
//  sin callar los valores ocultos y que conserva el orden de la fuente.
//

import Testing
@testable import GestorModelos

@Suite("Metadatos de la ficha", .estadoDePruebaPropio)
struct PresentacionMetadatosFichaTests {

    @Test("Sin cuantizaciones: texto honesto y sin valores")
    func sinCuantizaciones() {
        let vista = PresentacionMetadatosFicha.cuantizaciones([])
        #expect(vista.todas.isEmpty)
        #expect(vista.texto == "Sin dato")
        #expect(vista.resumen == "Sin dato")
        #expect(vista.ocultas == 0)
    }

    @Test("Vacíos y repetidos se descartan conservando el orden")
    func cuantizacionesUnicas() {
        let vista = PresentacionMetadatosFicha.cuantizaciones(
            ["  Q4_K_M ", "", "Q4_K_M", "Q8_0", "  "])
        #expect(vista.todas == ["Q4_K_M", "Q8_0"])
        #expect(vista.visibles == vista.todas)
        #expect(vista.ocultas == 0)
        #expect(vista.resumen == "Q4_K_M, Q8_0")
    }

    @Test("Más de cuatro valores: el resumen dice cuántos quedan")
    func cuantizacionesRecortadas() {
        let vista = PresentacionMetadatosFicha.cuantizaciones(
            ["a", "b", "c", "d", "e", "f"])
        #expect(vista.visibles == ["a", "b", "c", "d"])
        #expect(vista.todas.count == 6)
        #expect(vista.ocultas == 2)
        #expect(vista.resumen == "a, b, c, d · y 2 más")
    }

    @Test("Licencia ausente nunca arrastra una procedencia inventada")
    func licenciaAusente() {
        let sinValor = PresentacionMetadatosFicha.licencia(nil, fuente: "Repositorio Hugging Face")
        #expect(sinValor.texto == "Sin dato")
        #expect(sinValor.procedencia == nil)

        let noInformada = PresentacionMetadatosFicha.licencia(
            "Sin datos", fuente: "Versión Civitai", sinDato: "Sin datos")
        #expect(noInformada.texto == "Sin datos")
        #expect(noInformada.procedencia == nil)

        let sinDato = PresentacionMetadatosFicha.licencia("Sin dato", fuente: "Permisos Civitai")
        #expect(sinDato.texto == "Sin dato")
        #expect(sinDato.procedencia == nil)
    }

    @Test("Licencia publicada conserva valor y fuente")
    func licenciaPublicada() {
        let vista = PresentacionMetadatosFicha.licencia(" MIT ", fuente: " Repositorio Hugging Face ")
        #expect(vista.texto == "MIT")
        #expect(vista.procedencia == "Repositorio Hugging Face")

        let sinFuente = PresentacionMetadatosFicha.licencia("Apache-2.0", fuente: nil)
        #expect(sinFuente.texto == "Apache-2.0")
        #expect(sinFuente.procedencia == nil)
    }
}
