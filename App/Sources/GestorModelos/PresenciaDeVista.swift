import SwiftUI

/// Si una pantalla sigue puesta, aunque se haya sustituido por otra copia de sí misma o esté en dos ventanas.
///
/// Al volver a una sección, SwiftUI puede avisar de que la copia anterior desaparece cuando la nueva ya ha aparecido. Con un
/// almacén compartido por las dos, ese aviso atrasado pararía lo que la nueva acaba de poner en marcha.
@MainActor
final class PresenciaDeVista {
    /// Cada copia y si su ventana es la activa.
    private var copias: [UUID: Bool] = [:]

    var hay: Bool { !copias.isEmpty }

    /// Alguna copia está en la ventana activa: que otra pierda el foco no para lo que esta sigue.
    var activa: Bool { copias.values.contains(true) }

    func aparece(_ copia: UUID, activa: Bool = true) { copias[copia] = activa }

    func cambia(_ copia: UUID, activa: Bool) {
        if copias[copia] != nil { copias[copia] = activa }
    }

    /// Verdadero si era la última: solo entonces la pantalla se ha ido de verdad.
    func desaparece(_ copia: UUID) -> Bool {
        copias.removeValue(forKey: copia) != nil && copias.isEmpty
    }
}

private struct SigueLaPresencia: ViewModifier {
    let presencia: PresenciaDeVista
    let alAparecer: () -> Void
    let alCambiarActiva: (Bool) -> Void
    let alIrse: () -> Void
    @State private var copia = UUID()
    @Environment(\.scenePhase) private var escena

    func body(content: Content) -> some View {
        content
            .onAppear { presencia.aparece(copia, activa: escena == .active); alAparecer() }
            .onChange(of: escena) { _, nueva in
                presencia.cambia(copia, activa: nueva == .active)
                if presencia.hay { alCambiarActiva(presencia.activa) }
            }
            .onDisappear {
                if presencia.desaparece(copia) { alIrse() } else if presencia.hay { alCambiarActiva(presencia.activa) }
            }
    }
}

extension View {
    /// Como `onAppear` y `onDisappear`, para una vista cuyo almacén comparten todas sus copias. `alCambiarActiva` dice si alguna
    /// está en la ventana activa.
    func presencia(en presencia: PresenciaDeVista, alAparecer: @escaping () -> Void = {},
                   alCambiarActiva: @escaping (Bool) -> Void = { _ in }, alIrse: @escaping () -> Void) -> some View {
        modifier(SigueLaPresencia(presencia: presencia, alAparecer: alAparecer, alCambiarActiva: alCambiarActiva, alIrse: alIrse))
    }
}
