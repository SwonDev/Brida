//
//  ReveladoPunto.swift — entrada de dato nuevo en la gráfica
//
//  Solo el punto recién publicado se revela, una vez y en 0,20 s, con el
//  token de movimiento de Brida. Volver a la vista, cambiar filtros o
//  redibujar el histórico muestra todo completo. No se anima la cifra ni
//  el eje: el dato final es el único que se muestra.
//

import GestorModelosCore
import SwiftUI

@Observable
@MainActor
final class EstadoReveladoGrafica {
    private(set) var procesados: Set<String> = []

    func esNuevo(_ clave: String) -> Bool {
        guard !procesados.contains(clave) else { return false }
        procesados.insert(clave)
        return true
    }
}

struct ReveladoPunto: ViewModifier {
    let clave: String
    let revelar: Bool

    @State private var revelado = true
    @Environment(\.reducirMovimientoBrida) private var reducir
    private static let estado = EstadoReveladoGrafica()

    func body(content: Content) -> some View {
        content
            .opacity(revelado ? 1 : 0)
            .task(id: clave) {
                let nuevo = revelar && Self.estado.esNuevo(clave)
                if nuevo, !reducir {
                    // Se oculta de golpe y aparece fundiéndose: con el fundido en los dos sentidos parpadeaba.
                    revelado = false
                    await Task.yield()
                    withAnimation(MovimientoBrida.muelle(.estandar)) { revelado = true }
                } else {
                    revelado = true
                }
            }
    }
}

extension View {
    func reveladoPuntoP3(clave: String, revelar: Bool) -> some View {
        modifier(ReveladoPunto(clave: clave, revelar: revelar))
    }
}
