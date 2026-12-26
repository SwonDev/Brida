import Testing
@testable import GestorModelos

@Suite("Ranura de pruebas: bundle con o sin número", .estadoDePruebaPropio)
struct RanuraPruebasBridaTests {
    @Test func aceptaLaRanuraUnoSinNumero() {
        #expect(RanuraPruebasBrida.esBundle("dev.swon.brida.pruebas"))
    }

    @Test func aceptaLasRanurasNumeradas() {
        #expect(RanuraPruebasBrida.esBundle("dev.swon.brida.pruebas.8"))
    }

    @Test func rechazaLaAppDeUsuarioYOtrosSufijos() {
        #expect(!RanuraPruebasBrida.esBundle("dev.swon.brida"))
        #expect(!RanuraPruebasBrida.esBundle("dev.swon.brida.pruebas.x"))
        #expect(!RanuraPruebasBrida.esBundle(nil))
    }
}
