//
//  PieInventarioTotalTests.swift — el total del pie del inventario
//
//  El pie del Inventario suma los tamaños de las filas listadas (la misma fuente
//  que las filas visibles); los de tamaño desconocido no suman y el pie lo
//  indica con cota. Prueba con filas de tamaño conocido y desconocido.
//
import Foundation
import Testing
import GestorModelosCore
@testable import GestorModelos

@Suite("Pie del Inventario · total de las filas listadas", .estadoDePruebaPropio)
struct PieInventarioTotalTests {

    private let giga: Int64 = 1_073_741_824

    @Test("Conocidos y desconocidos: solo suman los conocidos y el pie acota con ≥")
    func mezclaConocidosYDesconocidos() {
        let filas = [
            FilaTamanoInventario(id: "a", bytes: 20 * giga),
            FilaTamanoInventario(id: "b", bytes: 4 * giga),
            FilaTamanoInventario(id: "c", bytes: nil),
        ]
        let resultado = PieInventarioTotal.calcular(filas)
        #expect(resultado.bytes == 24 * giga)
        #expect(resultado.sinMedir == 1)
        #expect(resultado.esCota)
        #expect(PieInventarioTotal.texto(resultado) == "≥ \(FormatoNumeros.bytes(24 * giga))")
        let nota = PieInventarioTotal.nota(resultado)
        #expect(nota?.contains("1 modelo sin tamaño medido") == true)
    }

    @Test("Todos conocidos: total exacto, sin cota ni aviso")
    func todosConocidos() {
        let filas = [
            FilaTamanoInventario(id: "a", bytes: 3 * giga),
            FilaTamanoInventario(id: "b", bytes: 1 * giga),
        ]
        let resultado = PieInventarioTotal.calcular(filas)
        #expect(!resultado.esCota)
        #expect(PieInventarioTotal.texto(resultado) == FormatoNumeros.bytes(4 * giga))
        #expect(PieInventarioTotal.nota(resultado) == nil)
    }

    @Test("Sin filas listadas: 0 exacto, no cota")
    func sinFilas() {
        let resultado = PieInventarioTotal.calcular([])
        #expect(resultado.bytes == 0)
        #expect(resultado.sinMedir == 0)
        #expect(!resultado.esCota)
        #expect(PieInventarioTotal.texto(resultado) == FormatoNumeros.bytes(0))
    }

    @Test("Todas desconocidas: sin dato y con el aviso de cuántas, nunca «0 B»")
    func todasDesconocidas() {
        let filas = [
            FilaTamanoInventario(id: "a", bytes: nil),
            FilaTamanoInventario(id: "b", bytes: nil),
        ]
        let resultado = PieInventarioTotal.calcular(filas)
        #expect(resultado.bytes == 0)
        #expect(resultado.sinMedir == 2)
        #expect(resultado.esCota)
        #expect(PieInventarioTotal.texto(resultado) == "Sin dato")
        #expect(PieInventarioTotal.nota(resultado)?.contains("2 modelos sin tamaño medido") == true)
    }
}