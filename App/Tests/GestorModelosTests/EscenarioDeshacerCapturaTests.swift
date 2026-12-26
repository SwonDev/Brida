import Testing
@testable import GestorModelos

@Suite("Escenario de captura de deshacer fallido", .estadoDePruebaPropio)
struct EscenarioDeshacerCapturaTests {
    @Test("La ranura de pruebas admite el escenario al abrir Galería")
    func admiteEnRanura() {
        #expect(ArgumentosCaptura.escenarioDeshacerFallido(
            en: ["Brida", "--seccion=galeria", "--escenario=deshacer-fallido"],
            bundleID: "dev.swon.brida.pruebas.3"
        ))
    }

    @Test("La app canónica ignora el escenario incluso con sección de captura")
    func canonicaIgnoraElEscenario() {
        #expect(!ArgumentosCaptura.escenarioDeshacerFallido(
            en: ["Brida", "--seccion=galeria", "--escenario=deshacer-fallido"],
            bundleID: "dev.swon.brida"
        ))
    }

    @Test("Sin sección explícita no activa el escenario")
    func requiereSeccion() {
        #expect(!ArgumentosCaptura.escenarioDeshacerFallido(
            en: ["Brida", "--escenario=deshacer-fallido"],
            bundleID: "dev.swon.brida.pruebas.3"
        ))
    }
}
