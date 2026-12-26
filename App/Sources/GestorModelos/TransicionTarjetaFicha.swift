//
//  TransicionTarjetaFicha.swift — de la tarjeta a su ficha y de vuelta
//
//  La ficha se abre desde el sitio de la tarjeta pulsada: un recorte crece desde su marco hasta llenar
//  la sección, y al cerrar vuelve a él. Es opaca mientras se mueve. El contenido se coloca una sola vez, a su tamaño final; solo se
//  mueve el recorte. Con Reducir movimiento queda un fundido corto. Sin bucles.
//

import GestorModelosCore
import SwiftUI

enum TransicionTarjetaFicha {
    static let espacio = "explorador"

    /// Entrada más lenta que salida, como manda el catálogo de DESIGN.md (0,28/0,16 s).
    /// Con Reducir movimiento queda el fundido corto: se pierde el recorrido, no el aviso.
    static func animacion(abierta: Bool, reducir: Bool) -> Animation {
        reducir
            ? MovimientoBrida.fundido(.rapido, reducir: true)
            : MovimientoBrida.muelle(abierta ? .entrada : .salida)
    }

    /// Recorte en un punto del recorrido: 0 es la tarjeta y 1 la ficha entera.
    nonisolated static func recorte(_ progreso: CGFloat, desde origen: CGRect, hasta area: CGRect) -> CGRect {
        func mezcla(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progreso }
        return CGRect(x: mezcla(origen.minX, area.minX), y: mezcla(origen.minY, area.minY),
                      width: max(0, mezcla(origen.width, area.width)),
                      height: max(0, mezcla(origen.height, area.height)))
    }

    /// Avance dentro de un tramo del recorrido, suavizado: 0 antes de `inicio` y 1 desde `fin`.
    nonisolated static func tramo(_ progreso: CGFloat, _ inicio: CGFloat, _ fin: CGFloat) -> CGFloat {
        let t = min(1, max(0, (progreso - inicio) / (fin - inicio)))
        return t * t * (3 - 2 * t)
    }

    /// Lo que se ve de la tarjeta. Sin ella (se abrió desde el teclado, un enlace o VoiceOver), la ficha
    /// crece desde casi su tamaño.
    nonisolated static func origen(_ marco: CGRect?, en area: CGRect) -> CGRect {
        guard let marco, !marco.isNull else { return area.insetBy(dx: area.width * 0.015, dy: area.height * 0.015) }
        let visible = marco.intersection(area)
        return visible.isNull || visible.isEmpty ? area.insetBy(dx: area.width * 0.015, dy: area.height * 0.015) : visible
    }
}

/// De qué tarjeta sale la ficha. Cada tarjeta a la vista deja cómo leer su marco y solo se lee al abrir: así no
/// cuesta nada al desplazarse. No es observable: nadie se redibuja porque cambie.
@MainActor
final class OrigenFicha {
    private var lectores: [String: () -> CGRect] = [:]
    private(set) var marco: CGRect?

    func registrar(_ id: String, _ leer: @escaping () -> CGRect) { lectores[id] = leer }
    func retirar(_ id: String) { lectores[id] = nil }

    /// Justo antes de abrir: después la tarjeta ya no está.
    func fijar(_ id: String) { marco = lectores[id]?() }
    func olvidar() { marco = nil }
}

extension EnvironmentValues {
    @Entry var origenFicha: OrigenFicha? = nil
}

private nonisolated struct RecorteFicha: Shape {
    let origen: CGRect?
    let progreso: CGFloat

    func path(in rect: CGRect) -> Path {
        // Abierta del todo no recorta: un foco puede salir de su marco.
        guard progreso < 1 else { return Path(rect.insetBy(dx: -40, dy: -40)) }
        return Path(TransicionTarjetaFicha.recorte(progreso, desde: TransicionTarjetaFicha.origen(origen, en: rect), hasta: rect))
    }
}

/// La ficha es un panel opaco mientras se mueve: tapa la rejilla en vez de mezclarse con ella, y nunca se
/// leen las dos a la vez.
private struct PanelQueCrece: ViewModifier, Animatable {
    let origen: CGRect?
    var progreso: CGFloat
    var animatableData: CGFloat {
        get { progreso }
        set { progreso = newValue }
    }

    func body(content: Content) -> some View {
        let recorte = RecorteFicha(origen: origen, progreso: progreso)
        // El borde y el fondo solo están mientras hay algo debajo que tapar.
        let tapa = TransicionTarjetaFicha.tramo(progreso, 0, 0.2) * (1 - TransicionTarjetaFicha.tramo(progreso, 0.9, 1))
        return content
            .opacity(TransicionTarjetaFicha.tramo(progreso, 0.1, 0.6))
            .background(Estilo.fondo.opacity(tapa))
            .clipShape(recorte)
            .overlay { recorte.stroke(Estilo.lineaFuerte.opacity(tapa), lineWidth: Estilo.grosorLinea).allowsHitTesting(false) }
    }
}

/// La rejilla se ve hasta que la ficha la ha tapado casi entera, y vuelve en cuanto empieza a dejarle sitio.
private struct DebajoDelPanel: ViewModifier, Animatable {
    var progreso: CGFloat
    var animatableData: CGFloat {
        get { progreso }
        set { progreso = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(TransicionTarjetaFicha.tramo(progreso, 0.15, 0.35))
    }
}

/// Crece desde `origen` y vuelve a él.
struct DesdeTarjeta: Transition {
    static let properties = TransitionProperties(hasMotion: false)

    let origen: CGRect?

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(PanelQueCrece(origen: origen, progreso: phase.isIdentity ? 1 : 0))
    }
}

struct BajoLaFicha: Transition {
    static let properties = TransitionProperties(hasMotion: false)

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(DebajoDelPanel(progreso: phase.isIdentity ? 1 : 0))
    }
}

private struct AnotaOrigenFicha: ViewModifier {
    let id: String
    @Environment(\.origenFicha) private var origen

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { espacio in
                    Color.clear.alCambiarDeDato(id, poner: { id in
                        origen?.registrar(id) { espacio.frame(in: .named(TransicionTarjetaFicha.espacio)) }
                    }, quitar: { origen?.retirar($0) })
                }
            }
    }
}

extension View {
    /// La ficha de este elemento se abrirá desde aquí.
    func origenDeFicha(_ id: String) -> some View { modifier(AnotaOrigenFicha(id: id)) }
}
