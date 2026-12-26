//
//  ElegidaALaVista.swift — la fila elegida se ve entera, fuera del borde que se funde
//
//  `scrollTo` deja la fila a ras del borde, justo en la franja que se desvanece, y no cuenta el relleno que se le ponga.
//  Aquí la fila elegida deja una marca y se desplaza lo justo con las mismas cuentas que el foco del teclado.
//

import AppKit
import SwiftUI

@MainActor
final class ElegidaALaVista {
    /// Por fila: al cambiar de elegida, SwiftUI todavía repasa la marca vieja después de poner la nueva.
    fileprivate var marcas: [AnyHashable: Debil] = [:]
    fileprivate struct Debil { weak var vista: NSView? }

    /// Enseña la fila `id` en cuanto está elegida y colocada. `siFalta`: aún no existe porque la lista es perezosa.
    func ensenar(_ id: some Hashable, siFalta traer: @escaping @MainActor () -> Void = {}) {
        Task {
            // Al abrir una ventana la fila tarda unos fotogramas en tener sitio.
            for intento in 0..<20 {
                if let marca = marcas[AnyHashable(id)]?.vista, marca.window != nil, !marca.bounds.isEmpty {
                    marca.window?.layoutIfNeeded()
                    FocoALaVista.mostrar(marca)
                    return
                }
                if intento == 0 { traer() }
                try await Task.sleep(for: .milliseconds(16))
            }
        }
    }
}

extension View {
    /// La fila `id` de una lista: mientras esté `elegida`, es la que `destino` puede enseñar.
    func fila(_ id: some Hashable, elegida: Bool, en destino: ElegidaALaVista) -> some View {
        background(alignment: .leading) {
            if elegida {
                // Cuenta también la franja que se funde: una fila a ras del borde se ve, pero a medio borrar.
                MarcaElegidaALaVista(id: id, destino: destino)
                    .frame(width: 1)
                    .padding(.vertical, -FundidoBordesBrida.largo)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct MarcaElegidaALaVista: NSViewRepresentable {
    let id: AnyHashable
    let destino: ElegidaALaVista

    final class Marca: NSView {
        override func hitTest(_ punto: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Marca {
        let marca = Marca()
        apuntar(marca)
        return marca
    }

    func updateNSView(_ marca: Marca, context: Context) { apuntar(marca) }

    private func apuntar(_ marca: Marca) {
        destino.marcas = destino.marcas.filter { $0.value.vista != nil && $0.value.vista !== marca }
        destino.marcas[id] = .init(vista: marca)
    }
}
