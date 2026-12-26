//
//  ZonaMenusBridaTests.swift — el clic derecho y el arrastre aciertan la fila después de desplazar la lista
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Clic derecho y arrastre en listas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ZonaMenusBridaTests {
    private struct Fila: Identifiable { let id: Int }

    @MainActor private final class Recogido {
        var zona: ZonaMenusBrida?
        var marcos: [String: () -> CGRect] = [:]
    }

    private struct ApuntaZona: View {
        let recogido: Recogido
        @Environment(\.zonaMenusBrida) private var zona
        var body: some View { Color.clear.onAppear { recogido.zona = zona } }
    }

    private struct Lista: View {
        let recogido: Recogido
        var body: some View {
            ScrollView {
                ListaBrida((0..<200).map(Fila.init)) { fila in
                    Text(verbatim: "fila \(fila.id)")
                        .frame(width: 300, height: 40)
                        .background { ApuntaZona(recogido: recogido) }
                        .marcoArrastreBrida("\(fila.id)") { id, marco in
                            recogido.marcos[id] = marco
                        } olvidar: { recogido.marcos[$0] = nil }
                        .menuContextualBrida([AccionMenuBrida(titulo: "\(fila.id)") {}])
                }
            }
            .frame(width: 300, height: 400)
        }
    }

    private static func detectores(_ vista: NSView) -> [DetectorClicDerecho.Vista] {
        ((vista as? DetectorClicDerecho.Vista).map { [$0] } ?? []) + vista.subviews.flatMap(detectores)
    }

    private static func lista(_ vista: NSView) -> NSScrollView? {
        (vista as? NSScrollView) ?? vista.subviews.lazy.compactMap(lista).first
    }

    @Test("Una sola vista atiende toda la lista y da la fila que hay bajo el puntero, también tras desplazar")
    func aciertaTrasDesplazar() async throws {
        let recogido = Recogido()
        let vista = NSHostingView(rootView: Lista(recogido: recogido))
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = vista
        defer { ventana.contentView = nil }

        // El centro de la ventana, en sus coordenadas.
        let centro = CGPoint(x: 150, y: 200)
        func filaDelCentro() -> Int? {
            guard let detector = Self.detectores(vista).first, let zona = recogido.zona else { return nil }
            return zona.fila(en: detector.convert(centro, from: nil))?.acciones.first.flatMap { Int($0.titulo) }
        }
        func arrastradaDelCentro() -> Int? {
            recogido.marcos.first { $0.value().contains(centro) }.flatMap { Int($0.key) }
        }
        func esperar(_ condicion: () -> Bool) async {
            for _ in 0..<500 where !condicion() {
                vista.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        await esperar { filaDelCentro() != nil && recogido.marcos.count >= 7 }
        let primera = try #require(filaDelCentro())
        #expect(arrastradaDelCentro() == primera)
        #expect(Self.detectores(vista).count == 1, "una por lista, no una por fila")

        let desplazable = try #require(Self.lista(vista))
        // Las filas se montan por tandas: hasta la última no hay lista que desplazar.
        await esperar { (desplazable.documentView?.frame.height ?? 0) > 5_000 }
        // Diez filas justas: alto, aire y regla de cada una.
        let filas = recogido.marcos.values.map { $0().minY }.sorted()
        let paso = filas[1] - filas[0]
        desplazable.contentView.scroll(to: NSPoint(x: 0, y: paso * 10))
        desplazable.reflectScrolledClipView(desplazable.contentView)
        await esperar { filaDelCentro() == primera + 10 }
        let detalle: Comment = "se ve \(desplazable.documentVisibleRect), paso \(paso), fila \(String(describing: filaDelCentro())), arrastrada \(String(describing: arrastradaDelCentro())), primera \(primera), puestas \(recogido.marcos.count)"
        #expect(filaDelCentro() == primera + 10, detalle)
        #expect(arrastradaDelCentro() == primera + 10, detalle)

        // Entre dos filas no hay nada que ofrecer: el clic sigue su camino.
        let detector = try #require(Self.detectores(vista).first)
        #expect(detector.acepta?(CGPoint(x: 150, y: -5)) == false)
        #expect(detector.acepta?(detector.convert(centro, from: nil)) == true)
    }
}
