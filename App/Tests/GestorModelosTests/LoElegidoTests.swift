//
//  LoElegidoTests.swift — lo que está elegido se lee, en todos los estilos
//
//  Se pinta la marca de verdad y se mide el color que queda debajo del texto; el del texto es el que da `Estilo.tinta`, el
//  único sitio del que puede salir. Así la prueba no repite las cuentas del código.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Lo elegido se lee", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct LoElegidoTests {
    typealias Tokens = ContrasteTokensTests

    static func conEstilo(_ tema: BaseEstilo, _ hacer: () throws -> Void) rethrows {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        TemaActivo.compartido.aspecto = AspectoBrida(base: tema)
        try hacer()
    }

    static func pintar(_ vista: some View, oscuro: Bool, ancho: CGFloat, alto: CGFloat) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: vista.environment(\.colorScheme, oscuro ? .dark : .light).frame(width: ancho, height: alto))
        host.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        host.layoutSubtreeIfNeeded()
        let mapa = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ancho), pixelsHigh: Int(alto), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        host.cacheDisplay(in: host.bounds, to: mapa)
        return mapa
    }

    static func color(_ mapa: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> SIMD3<Double> {
        let c = try #require(mapa.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        return SIMD3(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }

    @Test("Título, segunda línea e icono de lo elegido llegan a AA sobre su marca, en claro y en oscuro",
          arguments: BaseEstilo.allCases)
    func marca(tema: BaseEstilo) throws {
        try Self.conEstilo(tema) {
            for oscuro in [false, true] {
                for enBarra in [false, true] {
                    let tinta = Estilo.tinta(elegida: true, enBarra: enBarra)
                    for (nombre, fondo) in enBarra ? [("la barra", Estilo.barraFondo)]
                        : [("la superficie", Estilo.superficieOpaca), ("el fondo", Estilo.fondo)] {
                        let mapa = try Self.pintar(
                            MarcaElegida(enBarra: enBarra).background(fondo).background(Estilo.superficieOpaca),
                            oscuro: oscuro, ancho: 200, alto: 40)
                        // A media altura y lejos del piloto, que va a la derecha o abajo.
                        let debajo = try Self.color(mapa, 60, 20)
                        for (que, letra, minimo) in [("texto", tinta.texto, 4.5), ("segunda línea", tinta.secundario, 4.5), ("icono", tinta.icono, 3)] {
                            let razon = Tokens.razon(Tokens.rgb(letra, oscuro: oscuro), debajo)
                            #expect(razon >= minimo, "\(tema.rawValue) \(oscuro ? "oscuro" : "claro"), \(que) sobre \(nombre): \(razon)")
                        }
                    }
                }
            }
        }
    }

    @Test("El aro de foco se ve también encima de lo elegido", arguments: BaseEstilo.allCases)
    func aroSobreLoElegido(tema: BaseEstilo) throws {
        try Self.conEstilo(tema) {
            for oscuro in [false, true] {
                for enBarra in [false, true] {
                    @MainActor func corte(_ conAro: Bool) throws -> [SIMD3<Double>] {
                        let mapa = try Self.pintar(
                            MarcaElegida(enBarra: enBarra).anilloFocoBrida(conAro, enBarra: enBarra)
                                .background(enBarra ? Estilo.barraFondo : Estilo.superficieOpaca).background(Estilo.superficieOpaca),
                            oscuro: oscuro, ancho: 200, alto: 40)
                        // Del borde hacia dentro, a media altura: el aro, su filo y el relleno.
                        return try (0..<8).map { try Self.color(mapa, $0, 20) }
                    }
                    let con = try corte(true), sin = try corte(false)
                    // Lo que el aro añade: un píxel que cambia y que se separa de otro a dos pasos como mucho.
                    let mejor = con.indices.filter { Tokens.razon(con[$0], sin[$0]) > 1.2 }.flatMap { sitio in
                        con.indices.filter { abs($0 - sitio) <= 2 }.map { Tokens.razon(con[sitio], con[$0]) }
                    }.max() ?? 1
                    #expect(mejor >= 3, "\(tema.rawValue) \(oscuro ? "oscuro" : "claro") barra \(enBarra): \(mejor)")
                }
            }
        }
    }

    @Test("Nadie combina a mano el fondo de lo elegido con otra letra")
    func unSoloOrigen() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos")
        let archivos = try #require(FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil))
        // El texto sobre el acento lleno es de los botones; quien pinta algo elegido lo recibe de `tinta` o `textoElegido`.
        // `AspectoMotor+Brida` le da ese color al motor del terminal, que dibuja sus propios botones.
        let deBotones: Set<String> = ["Estilo.swift", "CajaBrida.swift", "ComponentesBrida.swift", "AspectoMotor+Brida.swift"]
        for case let archivo as URL in archivos where archivo.pathExtension == "swift" {
            let texto = try String(contentsOf: archivo, encoding: .utf8), nombre = archivo.lastPathComponent
            #expect(!texto.contains("textoSobreAcento") || deBotones.contains(nombre), "\(nombre) usa el texto de los botones")
            if texto.contains(".fondoElegido(") || texto.contains("MarcaElegida(") {
                #expect(texto.contains("textoElegido(") || texto.contains(".tinta("), "\(nombre) pinta lo elegido sin su letra")
            }
        }
    }
}
