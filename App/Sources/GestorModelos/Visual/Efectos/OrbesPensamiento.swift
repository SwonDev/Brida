//
//  OrbesPensamiento.swift — indicador secundario de trabajo
//
//  Una esfera pequeña de puntos al lado del estado real. No tiene texto,
//  ánimo ni progreso propio: la etiqueta existente sigue mandando. Se dibuja
//  solo mientras la fuente está ocupada, con Reduce Motion queda fija y no
//  ocupa el protagonismo compartido de las piezas principales.
//

import GestorModelosCore
import SwiftUI

/// Puntos precomputados en círculo. Ningún azar, ninguna física y una sola
/// propiedad animada: la fase.
enum FormaOrbes {
    static let puntos: [(x: CGFloat, y: CGFloat)] = (0..<12).map { i in
        let angulo = 2 * .pi * CGFloat(i) / 12
        return (0.5 + 0.34 * cos(angulo), 0.5 + 0.34 * sin(angulo))
    }

    static let lado: CGFloat = 14

    /// Brillo discreto de cada punto para una fase dada, sin color libre.
    static func intensidad(punto: Int, fase: Double) -> Double {
        0.35 + 0.65 * ((1 + sin(fase + Double(punto) * 0.52)) / 2)
    }
}

/// Fase del indicador. El controlador solo la mueve cuando la pieza está
/// activa, visible y con movimiento permitido.
@Observable
@MainActor
final class EstadoOrbes {
    private(set) var fase: Double = 0

    func avanzar() {
        fase = (fase + 0.16).truncatingRemainder(dividingBy: 2 * .pi)
    }
}

struct OrbesPensamiento: View {
    let activo: Bool

    @State private var estado = EstadoOrbes()
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        CicloEfectoBrida(actividad: activo, ritmoHz: 30, paso: { [estado] in
            estado.avanzar()
        }) { condiciones in
            Canvas { contexto, tamano in
                let fase = condiciones.reduceMovimiento ? 0 : estado.fase
                for (indice, punto) in FormaOrbes.puntos.enumerated() {
                    let lado = tamano.width * 0.13
                    let centro = CGPoint(x: punto.x * tamano.width, y: punto.y * tamano.height)
                    let rect = CGRect(
                        x: centro.x - lado / 2, y: centro.y - lado / 2,
                        width: lado, height: lado
                    )
                    contexto.fill(Path(ellipseIn: rect), with: .color(
                        Estilo.iconoTerciario.opacity(FormaOrbes.intensidad(punto: indice, fase: fase))
                    ))
                }
            }
            .frame(width: FormaOrbes.lado, height: FormaOrbes.lado)
            .accessibilityHidden(true)
        }
    }
}
