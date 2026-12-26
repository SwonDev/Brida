//
//  AccesoParaTodosTests.swift — bordes, formas, anuncios y movimiento para quien los necesita
//

import AppKit
import Charts
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Acceso para todos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AccesoParaTodosTests {
    private static func foto(_ vista: some View, ancho: CGFloat, alto: CGFloat) throws -> NSBitmapImageRep {
        let dibujo = ImageRenderer(content: vista.frame(width: ancho, height: alto).environment(\.colorScheme, .light))
        return NSBitmapImageRep(cgImage: try #require(dibujo.cgImage))
    }

    private static func color(_ mapa: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> SIMD3<Double> {
        let c = try #require(mapa.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        return SIMD3(c.redComponent, c.greenComponent, c.blueComponent)
    }

    // MARK: - Bordes

    @Test("Con «Mostrar bordes», un control y un campo enseñan el suyo en los quince estilos, aunque su estilo no lo lleve", arguments: TemaBrida.allCases)
    func bordes(tema: TemaBrida) throws {
        let antes = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = antes }
        TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)
        let piezas: [(String, AnyView)] = [
            ("control", AnyView(CaraControl())),
            ("campo", AnyView(CampoTextoBrida("", texto: .constant("")))),
        ]
        for (nombre, pieza) in piezas {
            for visibles in [false, true] {
                // En medio del lado de abajo: ahí no hay esquina ni texto.
                let mapa = try Self.foto(pieza.environment(\.bordesVisiblesBrida, visibles).frame(width: 80, height: 30)
                    .frame(width: 100, height: 50).background(Estilo.superficieOpaca), ancho: 100, alto: 50)
                let fondo = try Self.color(mapa, 50, 47)
                let borde = try (36...41).map { ContrasteTokensTests.razon(try Self.color(mapa, 50, $0), fondo) }.max() ?? 0
                if visibles { #expect(borde >= 3, "\(tema.rawValue), \(nombre): el borde se queda en \(borde)") }
                // Sin el ajuste, los de cristal y volumen no lo llevan: así se ve que la prueba mide el borde y no el relleno.
                if !visibles, nombre == "control", Estilo.ficha.panel.controlesSinBorde, Estilo.ficha.panel != .relieve {
                    #expect(borde < 3, "\(tema.rawValue): \(borde)")
                }
            }
        }
    }

    @Test("Con «Aumentar contraste», los colores que se pintan de verdad se leen en todos los temas", arguments: BaseEstilo.allCases)
    func contrasteReal(tema: BaseEstilo) {
        let antes = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = antes }
        TemaActivo.compartido.aspecto = AspectoBrida(base: tema)
        let normal = ContrasteTokensTests.rgb(Estilo.textoSecundario, oscuro: false)
        ContrasteDePrueba.$elevado.withValue(true) {
            #expect(ContrasteTokensTests.rgb(Estilo.textoSecundario, oscuro: false) != normal, "el ajuste no ha cambiado nada")
            for oscuro in [false, true] {
                let fallos = ContrasteTokensTests.pares(tema, oscuro: oscuro)
                    .filter { ["fondo", "superficie", "relleno", "rellenoHover"].contains($0.nombreFondo) && $0.razon < $0.minimo }
                #expect(fallos.isEmpty, "\(tema.rawValue): \(fallos)")
            }
        }
    }

    // MARK: - Sin color

    @Test("Sin color, cada estado tiene su forma; con él, todos son un punto")
    func formas() throws {
        func siluetas(_ sinColor: Bool) throws -> Set<Data> {
            Set(try SenalDeEstado.Forma.allCases.map { forma in
                let mapa = try Self.foto(SenalDeEstado(forma, color: .black, lado: 7).environment(\.sinSoloColorBrida, sinColor)
                    .frame(width: 20, height: 20).background(.white), ancho: 20, alto: 20)
                return try #require(mapa.representation(using: .png, properties: [:]))
            })
        }
        #expect(try siluetas(true).count == 4)
        #expect(try siluetas(false).count == 1)
    }

    @Test("Las dos curvas de Motores se distinguen por su trazo y su marca, y la leyenda los repite")
    func curvas() throws {
        #expect(MarcaDeSerie(0).trazo != MarcaDeSerie(1).trazo)
        let muestras = try [0, 1].map { indice in
            try #require(try Self.foto(MuestraDeSerie(marca: MarcaDeSerie(indice)).saturation(0).background(.white), ancho: 28, alto: 10)
                .representation(using: .png, properties: [:]))
        }
        #expect(muestras[0] != muestras[1])
        let codigo = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos/VistaMotores+Curvas.swift"), encoding: .utf8)
        #expect(codigo.contains(".lineStyle(marca(") && codigo.contains(".symbol(marca(") && codigo.contains("MuestraDeSerie(marca:"))
    }

    // MARK: - La paleta

    @Test("Al escribir se anuncia una vez, al parar; una flecha calla lo pendiente y dice lo elegido")
    func anuncios() async throws {
        var dichos: [String] = []
        let anunciador = AnunciadorLista(alParar: .milliseconds(120), entreFlechas: .milliseconds(30)) { dichos.append($0) }
        for texto in ["m", "mo", "mot"] { anunciador.haEscrito { "para \(texto)" } }
        #expect(dichos.isEmpty, "mientras se escribe no se habla")
        _ = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(10)) { !dichos.isEmpty }
        #expect(dichos == ["para mot"])
        anunciador.haEscrito { "12 resultados" }
        for fila in ["a", "b", "c"] { anunciador.haMovido { fila } }
        _ = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(10)) { dichos.count > 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(dichos == ["para mot", "c"])
        anunciador.haEscrito { "tarde" }
        anunciador.callar()
        try await Task.sleep(for: .milliseconds(200))
        #expect(dichos.count == 2, "con la paleta cerrada no se dice nada")
    }

    @Test("El anuncio dice cuántos hay y cuál está elegido, y lo que siempre se ofrece no cuenta como resultado")
    func resumen() {
        let fila = EntradaPaleta(id: "seccion:motores", familia: .seccion, titulo: "Motores", detalle: nil,
                                 visual: .icono(.uso, .accion), destino: .seccion("motores"), terminos: [])
        #expect(PanelBusquedaVista.resumenHablado(resultados: 3, elegida: fila).hasPrefix("3 "))
        #expect(PanelBusquedaVista.resumenHablado(resultados: 3, elegida: fila).hasSuffix(fila.hablada))
        #expect(PanelBusquedaVista.resumenHablado(resultados: 0, elegida: nil) == TextosZona02b.texto("zona02b.paleta.sin-resultados"))
        #expect(PanelBusquedaVista.resumenHablado(resultados: 1, elegida: nil) != PanelBusquedaVista.resumenHablado(resultados: 2, elegida: nil))
        #expect(fila.hablada.contains("Motores"))
    }

    // MARK: - Movimiento

    @Test("Con «Reducir movimiento» o sin imágenes animadas, un vídeo solo se mueve si se pide")
    func videos() {
        func reproduce(_ encima: Bool, _ pedido: Bool, _ reducir: Bool, _ animadas: Bool) -> Bool {
            VideoMuestraCivitai.reproduce(encima: encima, pedido: pedido, reducir: reducir, animadas: animadas)
        }
        #expect(reproduce(true, false, false, true), "con el puntero encima, como siempre")
        #expect(!reproduce(true, false, true, true))
        #expect(!reproduce(true, false, false, false))
        #expect(reproduce(false, true, true, false), "pedirlo siempre vale")
        #expect(!reproduce(false, false, false, true))
    }
}
