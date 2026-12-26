import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Esqueletos: la geometría no cambia con la carga", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct EsqueletoGeometriaTests {
    private static let formas: [FormaEsqueleto] = [.galeriaRejilla, .inventarioRejilla, .rejillaTarjetas]
    private static let anchos: [CGFloat] = [1100, 1440, 1920]

    @Test("El esqueleto de cada rejilla mide lo mismo con y sin pulso de carga")
    func pulsoNoCambiaGeometria() throws {
        for forma in Self.formas {
            for ancho in Self.anchos {
                let cargando = try MedidorBrida.medir(
                    EsqueletoBrida(forma: forma, seccion: "la galería", activo: true),
                    ancho: ancho, alto: 1400)
                let quieto = try MedidorBrida.medir(
                    EsqueletoBrida(forma: forma, seccion: "la galería", activo: false),
                    ancho: ancho, alto: 1400)
                #expect(cargando == quieto, "\(forma) a \(ancho) pt cambia de tamaño con el pulso")
                #expect(cargando.width == ancho, "\(forma) a \(ancho) pt no ocupa el ancho de su contenedor")
                #expect(cargando.height > 0, "\(forma) a \(ancho) pt no tiene alto")
            }
        }
    }

    @Test("El hueco de carga se distingue de la superficie sin competir con el contenido, en claro y oscuro")
    func huecoDistinguible() throws {
        for apariencia in [NSAppearance.Name.aqua, .darkAqua] {
            let anfitrion = NSHostingView(rootView:
                EsqueletoBrida(forma: .lineas, seccion: "la galería", activo: false)
                    .frame(width: 560)
                    .background(Estilo.superficie))
            anfitrion.appearance = NSAppearance(named: apariencia)
            anfitrion.frame = NSRect(origin: .zero, size: anfitrion.fittingSize)
            anfitrion.layoutSubtreeIfNeeded()
            let mapa = try #require(anfitrion.bitmapImageRepForCachingDisplay(in: anfitrion.bounds))
            anfitrion.cacheDisplay(in: anfitrion.bounds, to: mapa)
            let superficie = try #require(Self.luminancia(mapa, x: 1, y: 1))
            // La mitad inferior solo contiene huecos: la leyenda de texto queda arriba.
            var maximo = 1.0
            for y in (mapa.pixelsHigh / 2)..<mapa.pixelsHigh {
                guard let l = Self.luminancia(mapa, x: mapa.pixelsWide / 4, y: y) else { continue }
                maximo = max(maximo, (max(l, superficie) + 0.05) / (min(l, superficie) + 0.05))
            }
            // El estado lo dice la leyenda; los huecos acompañan y no deben parecer controles.
            #expect(maximo >= 1.1, "\(apariencia.rawValue): el hueco no se ve, \(maximo):1")
            #expect(maximo < 3, "\(apariencia.rawValue): el hueco pesa como un control, \(maximo):1")
        }
    }

    /// Luminancia relativa WCAG del píxel.
    private static func luminancia(_ mapa: NSBitmapImageRep, x: Int, y: Int) -> Double? {
        guard let color = mapa.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
        func lineal(_ c: CGFloat) -> Double {
            c <= 0.04045 ? Double(c) / 12.92 : pow((Double(c) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lineal(color.redComponent) + 0.7152 * lineal(color.greenComponent)
            + 0.0722 * lineal(color.blueComponent)
    }
}
