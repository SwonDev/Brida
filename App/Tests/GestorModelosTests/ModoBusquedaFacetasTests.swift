import Testing
@testable import GestorModelos

/// La línea de estado no dice «palabras exactas» cuando la consulta es solo de facetas.
@Suite("Modo de la búsqueda semántica con facetas", .estadoDePruebaPropio)
struct ModoBusquedaFacetasTests {
    @Test("Sin texto libre el modo es por facetas, aunque el backend responda «texto»")
    func soloFacetas() {
        #expect(PresentacionFaceta.modo(modo: "texto", textoLibre: "") == "por facetas")
        #expect(PresentacionFaceta.modo(modo: "texto", textoLibre: "   ") == "por facetas")
    }

    @Test("Con texto libre se conserva el modo del backend")
    func conTexto() {
        #expect(PresentacionFaceta.modo(modo: "semantico", textoLibre: "modelo") == "por significado")
        #expect(PresentacionFaceta.modo(modo: "texto", textoLibre: "modelo") == "por palabras exactas")
    }
}
