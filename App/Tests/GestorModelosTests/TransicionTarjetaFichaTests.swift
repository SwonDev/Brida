//
//  TransicionTarjetaFichaTests — geometría compartida tarjeta → ficha
//

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Transición tarjeta → ficha", .estadoCompartidoEnSerie)
struct TransicionTarjetaFichaTests {
    private static let raizApp = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let raiz = raizApp.appendingPathComponent("Sources/GestorModelos")

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    @Test("El recorte sale del marco de la tarjeta y acaba en la sección entera")
    func recorte() {
        let tarjeta = CGRect(x: 40, y: 120, width: 300, height: 400), area = CGRect(x: 0, y: 0, width: 1000, height: 700)
        #expect(TransicionTarjetaFicha.recorte(0, desde: tarjeta, hasta: area) == tarjeta)
        #expect(TransicionTarjetaFicha.recorte(1, desde: tarjeta, hasta: area) == area)
        let medio = TransicionTarjetaFicha.recorte(0.5, desde: tarjeta, hasta: area)
        #expect(medio == CGRect(x: 20, y: 60, width: 650, height: 550))
    }

    @Test("Una tarjeta a medio ver empieza en lo que se ve; sin tarjeta, casi a tamaño completo")
    func origen() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 700)
        #expect(TransicionTarjetaFicha.origen(CGRect(x: 0, y: -100, width: 300, height: 400), en: area)
                == CGRect(x: 0, y: 0, width: 300, height: 300))
        for sin in [nil, CGRect(x: 0, y: 900, width: 300, height: 400), .null] as [CGRect?] {
            let marco = TransicionTarjetaFicha.origen(sin, en: area)
            #expect(marco.width > 950 && marco.height > 650 && area.contains(marco))
        }
    }

    @Test("Los tramos no se salen de 0 a 1 y avanzan siempre")
    func tramos() {
        let valores = stride(from: CGFloat(-0.2), through: 1.2, by: 0.05).map { TransicionTarjetaFicha.tramo($0, 0.2, 0.6) }
        #expect(valores.first == 0 && valores.last == 1)
        #expect(zip(valores, valores.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test("La tarjeta que se abre dice dónde está, aunque se haya desplazado, y la que ya no está no")
    func origenDeLaTarjeta() async throws {
        let origen = OrigenFicha()
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        func vista(y: CGFloat) -> some View {
            Color.red.frame(width: 100, height: 80).origenDeFicha("a")
                .offset(x: 30, y: y)
                .frame(width: 400, height: 300, alignment: .topLeading)
                .coordinateSpace(.named(TransicionTarjetaFicha.espacio))
                .environment(\.origenFicha, origen)
        }
        let anfitrion = NSHostingView(rootView: vista(y: 50))
        ventana.contentView = anfitrion
        ventana.orderBack(nil)
        defer { ventana.close() }
        for _ in 0..<200 {
            origen.fijar("a")
            if origen.marco != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(origen.marco == CGRect(x: 30, y: 50, width: 100, height: 80))
        anfitrion.rootView = vista(y: 120)
        anfitrion.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        origen.fijar("a")
        #expect(origen.marco?.minY == 120)
        origen.fijar("b")
        #expect(origen.marco == nil)
    }

    @Test("Entrada 0,28 s y salida 0,16 s; Reduce Motion deja solo el fundido")
    func duraciones() {
        #expect(TransicionTarjetaFicha.animacion(abierta: true, reducir: false)
                == MovimientoBrida.muelle(.entrada))
        #expect(TransicionTarjetaFicha.animacion(abierta: false, reducir: false)
                == MovimientoBrida.muelle(.salida))
        #expect(TransicionTarjetaFicha.animacion(abierta: true, reducir: true)
                == MovimientoBrida.fundido(.rapido, reducir: true))
        #expect(MovimientoBrida.entrada == 0.28)
        #expect(MovimientoBrida.salida == 0.16)
        #expect(MovimientoBrida.salida < MovimientoBrida.entrada)
    }

    @Test("Sin bucle: la transición vive solo en el cambio y el contador vuelve a cero")
    @MainActor
    func sinBucle() throws {
        let texto = try fuente("TransicionTarjetaFicha.swift")
        for prohibida in ["repeatForever", "repeatCount", "TimelineView", "TimelineSchedule"] {
            #expect(!texto.contains(prohibida), "bucle en la transición: \(prohibida)")
        }
        let contador = ContadorMovimiento()
        contador.empieza()
        MovimientoBrida.animar(nil) { contador.termina() }
        #expect(contador.activas == 0)
    }

    @Test("Se anima cuando la ficha se ve de verdad, y con el teclado no")
    func enganches() throws {
        let vista = try fuente("VistaExplorador.swift")
        // El almacén tiene la ficha un instante después del clic: animar el clic no animaba nada.
        #expect(vista.contains(".animation(animacionFicha, value: fichaVisible)"))
        #expect(vista.contains("fichaEnSeco ? nil : TransicionTarjetaFicha.animacion("))
        #expect(vista.contains("MovimientoBrida.animar(nil) { fichaAbierta = true }"))
        let galeria = try fuente("GaleriaCivitai.swift")
        #expect(galeria.contains(".origenDeFicha(item.id)"))
        #expect(galeria.contains("idParaRestaurar = item.id"))
        #expect(galeria.contains("abrirInmediato(item)"))
    }
}
