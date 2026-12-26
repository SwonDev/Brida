//
//  HojaPieFijoTests.swift — los botones de una hoja larga siguen a la vista
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Observable
@MainActor
private final class MedidaPie {
    var marco = CGRect.zero
}

private struct RaizHojaLarga: View {
    let medida: MedidaPie
    let altoContenido: CGFloat
    let superposiciones: SuperposicionesBrida

    var body: some View {
        ZStack {
            Color.clear
            CapaSuperposiciones()
        }
        .hojaBrida(isPresented: .constant(true), titulo: "Hoja larga", pieFijo: true) {
            VStack(spacing: 0) {
                DesplazableBrida { Color.clear.frame(height: altoContenido) }
                Color.clear.frame(height: 40)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { medida.marco = $0 })
            }
        }
        .environment(superposiciones)
        .environment(\.reducirMovimientoBrida, true)
    }
}

@Suite("Hojas con pie fijo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct HojaPieFijoTests {
    private func pie(altoContenido: CGFloat) async throws -> CGRect {
        let medida = MedidaPie()
        let host = NSHostingView(rootView: RaizHojaLarga(medida: medida, altoContenido: altoContenido,
                                                         superposiciones: SuperposicionesBrida(pilaDeshacer: PilaDeshacer())))
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        defer { ventana.contentView = nil }
        _ = await esperarConPlazo(cada: .milliseconds(20)) {
            host.layoutSubtreeIfNeeded()
            return medida.marco.height != 0
        }
        host.layoutSubtreeIfNeeded()
        return medida.marco
    }

    @Test("Con más contenido del que cabe, el pie queda dentro de la ventana")
    func contenidoLargo() async throws {
        let marco = try await pie(altoContenido: 2000)
        #expect(marco.height == 40)
        #expect(marco.maxY <= 600)
        #expect(marco.minY > 300)
    }

    @Test("Con poco contenido, la hoja no se estira")
    func contenidoCorto() async throws {
        let marco = try await pie(altoContenido: 100)
        #expect(marco.height == 40)
        #expect(marco.maxY < 450)
    }
}
