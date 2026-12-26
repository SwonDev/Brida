//
//  MapaAlmacenamientoTests.swift — regresión del mapa de almacenamiento con datos
//  reales de `modelos-control almacenamiento --json`. El treemap debe cubrir
//  todo el lienzo, sin huecos ni solapes, y con áreas proporcionales a bytes.
//

import GestorModelosCore
import Testing

@Suite("Mapa del almacenamiento", .estadoDePruebaPropio)
struct MapaAlmacenamientoTests {
    private func respuesta() throws -> RespuestaAlmacenamiento {
        try Fixture.decodificar(RespuestaAlmacenamiento.self, "almacenamiento_mapa_real")
    }

    @Test("El mapa con datos reales cubre el lienzo y no deja huecos")
    func cubreLienzo() throws {
        let entradas = PresentacionMapa.entradas(try respuesta())
        #expect(entradas.count > 100)

        for eje in EjeMapa.allCases {
            let bloques = PresentacionMapa.bloques(entradas, eje: eje)
            let piezas = PresentacionMapa.layout(bloques, ancho: 820, alto: 240)
            #expect(!piezas.isEmpty)
            let area = piezas.reduce(0.0) { $0 + $1.rect.ancho * $1.rect.alto }
            #expect(abs(area - 820 * 240) < 1, "\(eje.titulo): área \(area) ≠ 196800")
            for pieza in piezas {
                #expect(pieza.rect.x >= -0.001 && pieza.rect.y >= -0.001)
                #expect(pieza.rect.x + pieza.rect.ancho <= 820.001)
                #expect(pieza.rect.y + pieza.rect.alto <= 240.001)
            }
        }
    }

    @Test("Ningún bloque se solapa con otro")
    func sinSolapes() throws {
        let entradas = PresentacionMapa.entradas(try respuesta())
        let piezas = PresentacionMapa.layout(
            PresentacionMapa.bloques(entradas, eje: .modalidad), ancho: 820, alto: 240)
        for i in piezas.indices {
            for j in piezas.indices where j > i {
                let a = piezas[i].rect, b = piezas[j].rect
                let dx = min(a.x + a.ancho, b.x + b.ancho) - max(a.x, b.x)
                let dy = min(a.y + a.alto, b.y + b.alto) - max(a.y, b.y)
                #expect(dx <= 0.001 || dy <= 0.001, "solape \(a) / \(b)")
            }
        }
    }

    @Test("El área de cada bloque es proporcional a sus bytes")
    func areasProporcionales() throws {
        let entradas = PresentacionMapa.entradas(try respuesta())
        let bloques = PresentacionMapa.bloques(entradas, eje: .proveedor)
        let piezas = PresentacionMapa.layout(bloques, ancho: 820, alto: 240)
        let totalBytes = Double(bloques.filter { $0.bytes > 0 }.map(\.bytes).reduce(0, +))
        for pieza in piezas {
            let esperado = Double(pieza.bloque.bytes) / totalBytes * 820 * 240
            let real = pieza.rect.ancho * pieza.rect.alto
            #expect(abs(real - esperado) < 1, "\(pieza.bloque.titulo): \(real) vs \(esperado)")
        }
    }
}
