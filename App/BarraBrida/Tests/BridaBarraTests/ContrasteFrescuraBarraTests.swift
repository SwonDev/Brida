//
//  ContrasteFrescuraBarraTests.swift — contraste de los textos de la barra y de la frescura obsoleta
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

@Suite("Contraste de la frescura de la barra", .estadoCompartidoEnSerie)
@MainActor
struct ContrasteFrescuraBarraTests {
    typealias RGB = SIMD3<Double>

    /// El color ya pintado: si es translúcido, mezclado con el fondo que tiene debajo.
    static func rgb(_ color: Color, sobre fondo: RGB = RGB(1, 1, 1), oscuro: Bool) -> RGB {
        var resultado = RGB(0, 0, 0)
        let apariencia = NSAppearance(named: oscuro ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        apariencia.performAsCurrentDrawingAppearance {
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
            let alfa = Double(ns.alphaComponent)
            resultado = RGB(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent)) * alfa
                + fondo * (1 - alfa)
        }
        return resultado
    }

    static func luminancia(_ c: RGB) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.x) + 0.7152 * lin(c.y) + 0.0722 * lin(c.z)
    }

    static func razon(_ a: RGB, _ b: RGB) -> Double {
        let (la, lb) = (luminancia(a), luminancia(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    @Test("Los textos de la barra superan 4,5:1 en claro y oscuro, también la lectura obsoleta",
          arguments: TemaBrida.allCases, [false, true])
    func contrasteDeTextos(tema: TemaBrida, oscuro: Bool) {
        AspectoBarra.compartido.aplicar(AspectoBrida(tema: tema))
        defer { AspectoBarra.compartido.aplicar(AspectoBrida(tema: .deFabrica)) }
        let fondos = [("superficie", DisenoBarra.superficie), ("relleno", DisenoBarra.relleno),
                      ("tonoAviso", DisenoBarra.tonoAviso)]
        var fallos: [String] = []
        for (nombreFondo, fondo) in fondos {
            let bajo = Self.rgb(fondo, oscuro: oscuro)
            for (nombre, color) in [("texto", DisenoBarra.texto), ("textoCuerpo", DisenoBarra.textoCuerpo),
                                    ("textoSecundario", DisenoBarra.textoSecundario),
                                    ("desconocido", DisenoBarra.desconocido),
                                    ("frescura", DisenoBarra.colorFrescura(obsoleta: false)),
                                    ("frescura obsoleta", DisenoBarra.colorFrescura(obsoleta: true))] {
                let razon = Self.razon(Self.rgb(color, sobre: bajo, oscuro: oscuro), bajo)
                if razon < 4.5 {
                    fallos.append("\(nombre) sobre \(nombreFondo) \(oscuro ? "oscuro" : "claro"): \(String(format: "%.2f", razon)):1")
                }
            }
        }
        #expect(fallos.isEmpty, "\(fallos)")
    }

    @Test("La frescura obsoleta se atenúa sin confundirse con la fresca", arguments: TemaBrida.allCases)
    func frescuraObsoletaAtenuada(tema: TemaBrida) {
        AspectoBarra.compartido.aplicar(AspectoBrida(tema: tema))
        defer { AspectoBarra.compartido.aplicar(AspectoBrida(tema: .deFabrica)) }
        for oscuro in [false, true] {
            let fresca = Self.rgb(DisenoBarra.colorFrescura(obsoleta: false), oscuro: oscuro)
            let obsoleta = Self.rgb(DisenoBarra.colorFrescura(obsoleta: true), oscuro: oscuro)
            #expect(obsoleta != fresca)
        }
    }
}
