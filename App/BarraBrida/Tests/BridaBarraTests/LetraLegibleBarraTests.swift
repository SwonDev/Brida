//
//  LetraLegibleBarraTests.swift — el panel de la barra no baja de 11 pt, como la app
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

@Suite("Letra legible en la barra", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct LetraLegibleBarraTests {
    @Test("Pedir menos de 11 pt da la misma letra que pedir 11")
    func minimo() {
        #expect(DisenoBarra.tamanoMinimo >= 11)
        for pedido: CGFloat in [6, 9, 10] {
            #expect(DisenoBarra.lectura(pedido) == DisenoBarra.lectura(DisenoBarra.tamanoMinimo))
            #expect(DisenoBarra.mono(pedido) == DisenoBarra.mono(DisenoBarra.tamanoMinimo))
        }
        #expect(DisenoBarra.lectura(12) != DisenoBarra.lectura(11))
    }

    @Test("La barra lee el tamaño de letra elegido en Brida y crece lo mismo que la app")
    func crece() throws {
        let nombre = "barra.letra.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: nombre))
        defer {
            defaults.removePersistentDomain(forName: nombre)
            AspectoBarra.compartido.aplicar(.deFabrica)
        }
        AspectoBarra.compartido.leer(defaults)
        let (letra, ancho) = (DisenoBarra.lectura(12), DisenoBarra.anchoPanel)
        #expect(AspectoBarra.compartido.tamano == .estandar && ancho == 400)
        defaults.set(TamanoTextoBrida.maximo.rawValue, forKey: TamanoTextoBrida.clavePreferencia)
        AspectoBarra.compartido.leer(defaults)
        #expect(AspectoBarra.compartido.tamano == .maximo)
        #expect(DisenoBarra.lectura(12) != letra && DisenoBarra.anchoPanel > ancho)
        #expect(TamanoTextoBrida.maximo.puntos(base: 10) >= 1.5 * TamanoTextoBrida.estandar.puntos(base: 10))
    }
}
