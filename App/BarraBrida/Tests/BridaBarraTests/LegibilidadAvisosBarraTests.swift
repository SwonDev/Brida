//
//  LegibilidadAvisosBarraTests.swift — los avisos largos de la barra se ven completos
//

import AppKit
import SwiftUI
import Testing
@testable import BarraBrida

@Suite("Avisos largos de la barra", .estadoCompartidoEnSerie)
@MainActor
struct LegibilidadAvisosBarraTests {
    @Test("Un aviso largo ocupa las líneas que necesita y no se corta a las dos")
    func avisoLargoSinRecorte() {
        LetrasDePrueba.registrar()
        let texto = "«Acceso almacenamiento» es de una versión anterior y conviene renovarlo para que los discos externos sigan a mano."
        func alto(ancho: CGFloat) -> CGFloat {
            let fila = FilaPorResolverBarra(texto: texto, tono: .trabajando) {
                Button("Arreglar acceso") {}
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .fixedSize()
            }
            .frame(width: ancho)
            .background(DisenoBarra.superficie)
            let host = NSHostingView(rootView: fila)
            host.frame = NSRect(x: 0, y: 0, width: ancho, height: 200)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let ancho = alto(ancho: 400)
        let estrecho = alto(ancho: 300)
        #expect(estrecho > ancho + 4, "el aviso se corta en dos líneas: 400 → \(ancho) pt, 300 → \(estrecho) pt")
    }
}
