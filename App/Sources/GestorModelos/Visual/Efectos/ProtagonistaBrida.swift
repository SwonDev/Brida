//
//  ProtagonistaBrida.swift — un gesto único cuando pasa algo que se esperaba
//
//  Un modelo que acaba de cargar, una creación terminada, un tema nuevo. Se dibuja una vez, en menos de
//  300 ms, encima de lo que cambió y sin moverlo; no repite, no bloquea y no se dispara al aparecer la
//  vista. Cada carácter de movimiento tiene el suyo. Con Reducir movimiento no hay gesto:
//  el cambio ya se lee en el texto.
//

import GestorModelosCore
import SwiftUI

/// Avance de 0 a 1 que SwiftUI interpola en cada fotograma.
private struct GestoProtagonista: ViewModifier, Animatable {
    var progreso: Double
    let caracter: CaracterMovimiento
    let pieza: PiezaForma
    var animatableData: Double {
        get { progreso }
        set { progreso = newValue }
    }

    /// Sube y baja una vez: 0 en los extremos y 1 a la mitad.
    private var pulso: Double { sin(.pi * min(1, max(0, progreso))) }
    private var activo: Bool { progreso > 0 && progreso < 1 }

    func body(content: Content) -> some View {
        content.overlay {
            if activo {
                gesto.clipShape(Estilo.forma(pieza)).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var gesto: some View {
        switch caracter {
        case .sereno:
            Estilo.forma(pieza).strokeBorder(Estilo.acento.opacity(pulso), lineWidth: Estilo.grosorFoco)
        case .fluido:
            // Un brillo da una vuelta al borde.
            Estilo.forma(pieza).inset(by: 1)
                .trim(from: max(0, progreso - 0.28), to: min(1, progreso))
                .stroke(Estilo.acento.opacity(min(1, pulso * 1.6)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        case .seco:
            // El borde, encendido y apagado sin medias tintas. Nunca el relleno: en un lienzo entero sería un fogonazo.
            Rectangle().strokeBorder(Estilo.texto, lineWidth: Estilo.grosorFoco).opacity(progreso < 0.4 ? 1 : 0)
        case .mecanico:
            // El piloto se enciende de golpe y se apaga despacio.
            Rectangle().fill(Estilo.acento)
                .frame(width: 6, height: 6)
                .shadow(color: Estilo.acento, radius: 4)
                .opacity(1 - progreso)
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        case .papel:
            // La tinta recorre el papel de un lado a otro.
            franja(ancho: 0.45, color: Estilo.texto.opacity(0.10))
        case .organico:
            franja(ancho: 0.7, color: Estilo.acento.opacity(0.14))
        case .pixel:
            Rectangle().fill(Estilo.acento.opacity(0.55)).revelaPorCuadros(progreso, lado: 4)
                .opacity(1 - progreso)
        }
    }

    /// Banda suave que cruza una vez, sin salirse.
    private func franja(ancho: Double, color: Color) -> some View {
        let centro = -ancho + progreso * (1 + 2 * ancho)
        return LinearGradient(stops: [
            .init(color: color.opacity(0), location: 0),
            .init(color: color, location: 0.5),
            .init(color: color.opacity(0), location: 1),
        ], startPoint: UnitPoint(x: centro - ancho / 2, y: 0.4), endPoint: UnitPoint(x: centro + ancho / 2, y: 0.6))
    }
}

private struct Protagonista<Valor: Equatable>: ViewModifier {
    let valor: Valor
    let cuando: (_ antes: Valor, _ ahora: Valor) -> Bool
    let pieza: PiezaForma
    let caracter: CaracterMovimiento
    @Environment(\.reducirMovimientoBrida) private var reducir
    @State private var progreso = 1.0

    func body(content: Content) -> some View {
        content
            .modifier(GestoProtagonista(progreso: progreso, caracter: caracter, pieza: pieza))
            .onChange(of: valor) { antes, ahora in
                guard !reducir, cuando(antes, ahora) else { return }
                progreso = 0
                withAnimation(MovimientoBrida.gesto) { progreso = 1 }
            }
    }
}

private struct RevelaPorCuadros: ViewModifier, Animatable {
    var progreso: Double
    let lado: Double
    var animatableData: Double {
        get { progreso }
        set { progreso = newValue }
    }

    private static let biblioteca = ShaderBrida.urlBiblioteca.map { ShaderLibrary(url: $0) }

    func body(content: Content) -> some View {
        if let biblioteca = Self.biblioteca {
            content.colorEffect(
                Shader(function: ShaderFunction(library: biblioteca, name: "revelaPorCuadros"),
                       arguments: [.boundingRect, .float(progreso), .float(lado)]),
                isEnabled: progreso < 1)
        } else {
            content.opacity(progreso)
        }
    }
}

extension View {
    /// Un gesto único, con el contorno de `pieza`, cuando `valor` cambia. `cuando` lo limita al paso que se celebra:
    /// de cargando a cargado, no de «aún no lo sé» a «ya estaba cargado».
    func protagonista<Valor: Equatable>(al valor: Valor, cuando: @escaping (_ antes: Valor, _ ahora: Valor) -> Bool = { _, _ in true },
                                        pieza: PiezaForma = .panel,
                                        caracter: CaracterMovimiento = MovimientoBrida.caracter) -> some View {
        modifier(Protagonista(valor: valor, cuando: cuando, pieza: pieza, caracter: caracter))
    }

    /// Aparece por cuadros de `lado` puntos según avanza `progreso`, de 0 a 1.
    func revelaPorCuadros(_ progreso: Double, lado: Double) -> some View {
        modifier(RevelaPorCuadros(progreso: progreso, lado: lado))
    }
}
