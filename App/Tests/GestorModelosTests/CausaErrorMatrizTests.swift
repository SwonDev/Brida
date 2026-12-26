//
//  CausaErrorMatrizTests.swift — causa concreta del error forzado por sección
//

import Testing
@testable import GestorModelos

@Suite("Causa del error forzado por sección", .estadoDePruebaPropio)
struct CausaErrorMatrizTests {
    @Test("Favoritos lee un almacén local, Civitai y HF leen la red, el resto un servicio local")
    func causaPorTipo() {
        #expect(CausaErrorMatriz.seccion("favoritos").contains("almacén de favoritos"))
        #expect(CausaErrorMatriz.seccion("civitai").contains("La red"))
        #expect(CausaErrorMatriz.seccion("hf").contains("La red"))
        #expect(CausaErrorMatriz.seccion("galeria").contains("servicio local"))
    }

    @Test("la causa no repite el título de la sección")
    func noRepiteElTitulo() {
        for id in ["favoritos", "civitai", "hf", "galeria", "cuentas"] {
            #expect(!CausaErrorMatriz.seccion(id).lowercased().hasPrefix("no se pudo"))
        }
    }
}
