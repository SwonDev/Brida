//
//  BarraCifrasTests — la barra de estadísticas elige su disposición según el ancho.
//
//  Comportamiento pedido: a ancho suficiente, una fila; si no cabe, una rejilla
//  de 2 columnas; si tampoco, una lista vertical etiqueta–valor. Nunca se parte
//  un número en caracteres sueltos. Se mide la maquetación real en memoria.
//

import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Barra de estadísticas con cifras en vertical", .estadoDePruebaPropio)
@MainActor
struct BarraCifrasDisposicionTests {
    private let cifras = [
        CifraBarra(etiqueta: "Inventario", valor: "477,3 GB"),
        CifraBarra(etiqueta: "Libre", valor: "554,9 GB"),
        CifraBarra(etiqueta: "Volumen", valor: "1.907,5 GB"),
    ]

    /// Ancho natural de una disposición: se mide sin que el marco la estire.
    private func anchoNatural<Vista: View>(_ vista: Vista) throws -> CGFloat {
        try MedidorBrida.medir(vista.fixedSize(), ancho: 4000, interior: true).width
    }

    private func alturaCon<Vista: View>(_ vista: Vista, ancho: CGFloat) throws -> CGFloat {
        try MedidorBrida.medir(vista, ancho: ancho).height
    }

    @Test("con ancho suficiente la barra va en una sola fila")
    func filaCuandoCabe() throws {
        let fila = FilaCifras(cifras: cifras, fraccion: 0.7, tinte: Estilo.acento)
        let ancho = try anchoNatural(fila) + 8
        let barra = BarraCifrasBrida(cifras: cifras, fraccion: 0.7)
        #expect(try alturaCon(barra, ancho: ancho) == alturaCon(fila, ancho: ancho))
    }

    @Test("si la fila no cabe, pasa a rejilla de 2 columnas")
    func rejillaCuandoNoCabeLaFila() throws {
        let fila = FilaCifras(cifras: cifras, fraccion: 0.7, tinte: Estilo.acento)
        let rejilla = RejillaCifras(cifras: cifras, fraccion: 0.7, tinte: Estilo.acento)
        let anchoRejilla = try anchoNatural(rejilla)
        let ancho = anchoRejilla + 8
        #expect(ancho < (try anchoNatural(fila)), "la rejilla debe ser más estrecha que la fila")
        let barra = BarraCifrasBrida(cifras: cifras, fraccion: 0.7)
        #expect(try alturaCon(barra, ancho: ancho) == alturaCon(rejilla, ancho: ancho))
    }

    @Test("si ni la rejilla cabe, cada cifra va en su línea (lista etiqueta–valor)")
    func listaCuandoNoCabeLaRejilla() throws {
        let rejilla = RejillaCifras(cifras: cifras, fraccion: 0.7, tinte: Estilo.acento)
        let lista = ListaCifras(cifras: cifras, fraccion: 0.7, tinte: Estilo.acento)
        let ancho: CGFloat = 240
        #expect(ancho < (try anchoNatural(rejilla)), "el caso estrecho debe no caber la rejilla")
        let barra = BarraCifrasBrida(cifras: cifras, fraccion: 0.7)
        #expect(try alturaCon(barra, ancho: ancho) == alturaCon(lista, ancho: ancho))
    }
}
