//
//  EsqueletosAlturaTests.swift — una carga no empuja la ventana: cabe en el sitio que le dan
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@MainActor
@Suite("Altura de los esqueletos de carga", .estadoDePruebaPropio)
struct EsqueletosAlturaTests {
    @Test("La carga de una sección a 1.100 × 800 deja a la vista lo que tiene encima",
          arguments: [FormaEsqueleto.inventario, .inventarioRejilla, .recomendados, .recomendadosRejilla,
                      .galeriaRejilla, .civitai, .catalogo, .rejillaTarjetas, .listaFilas, .listaX, .inicio, .uso,
                      .almacenamiento, .descargas, .formulario, .tablaSuelta])
    func cabe(_ forma: FormaEsqueleto) {
        let ventana = CGSize(width: 1_100, height: 800)
        let anfitrion = NSHostingController(rootView: VStack(spacing: 0) {
            Color.clear.frame(height: 52)
            EsqueletoBrida(forma: forma, seccion: "prueba")
        })
        #expect(anfitrion.sizeThatFits(in: ventana).height <= ventana.height)
    }
}
