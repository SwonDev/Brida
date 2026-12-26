//
//  ZonaMenusBrida.swift — el clic derecho de una lista entera, con una sola vista de AppKit
//
//  El clic derecho lo capta una vista de AppKit. Con una por fila, cada fila que entraba o salía al desplazar obligaba a
//  la ventana a rehacer su zona de arrastre y a buscar otra vez qué hay bajo el puntero. La lista pone una sola, y cada
//  fila solo le dice dónde está cuando se le pregunta.
//

import SwiftUI

/// Las filas con menú de una lista.
@MainActor
final class ZonaMenusBrida {
    /// Lo que ofrece una fila y dónde está. Su sitio se mide al pulsar, no al desplazar.
    final class Fila {
        let id = UUID()
        private(set) var acciones: [AccionMenuBrida] = []
        var marco: () -> CGRect = { .zero }

        func ofrecer(_ nuevas: [AccionMenuBrida]) { acciones = nuevas }
    }

    static let espacio = "zona-menus"
    private var filas: [UUID: Fila] = [:]

    func poner(_ fila: Fila) { filas[fila.id] = fila }
    func quitar(_ fila: Fila) { filas[fila.id] = nil }

    /// La fila que hay en `punto`, en las coordenadas de la lista.
    func fila(en punto: CGPoint) -> Fila? {
        filas.values.first { !$0.acciones.isEmpty && $0.marco().contains(punto) }
    }
}

extension EnvironmentValues {
    /// La lista que atiende el clic derecho de sus filas. Fuera de una lista, cada vista pone la suya.
    @Entry var zonaMenusBrida: ZonaMenusBrida? = nil
}

extension View {
    /// Atiende con una sola vista los `menuContextualBrida` de las filas de dentro. Va en la lista o la rejilla.
    func zonaDeMenusBrida() -> some View { modifier(ModificadorZonaMenus()) }
}

private struct ModificadorZonaMenus: ViewModifier {
    @State private var zona = ZonaMenusBrida()

    func body(content: Content) -> some View {
        content
            .environment(\.zonaMenusBrida, zona)
            .overlay {
                DetectorClicDerecho(acepta: { zona.fila(en: $0) != nil }) { pulsacion in
                    guard let fila = zona.fila(en: pulsacion.enVista) else { return }
                    PresentadorMenuBrida.compartido.abrir(
                        dueno: fila.id, titulo: TextosZona02d.t("capa.acciones"), acciones: fila.acciones,
                        ancla: CGRect(origin: pulsacion.pantalla, size: .zero), ventana: pulsacion.ventana)
                }
            }
            .coordinateSpace(.named(ZonaMenusBrida.espacio))
    }
}

/// Apunta la fila en su lista mientras está puesta.
struct FilaEnZonaMenus: ViewModifier {
    let zona: ZonaMenusBrida
    let acciones: [AccionMenuBrida]
    @State private var fila = ZonaMenusBrida.Fila()

    func body(content: Content) -> some View {
        // No lo observa nadie: solo se lee al hacer clic derecho.
        let _ = fila.ofrecer(acciones)
        content
            .background {
                GeometryReader { espacio in
                    Color.clear.onAppear {
                        fila.marco = { espacio.frame(in: .named(ZonaMenusBrida.espacio)) }
                        zona.poner(fila)
                    }
                }
            }
            .onDisappear { zona.quitar(fila) }
    }
}
