import GestorModelosCore
import SwiftUI

struct EntradaRotorModalidad: Identifiable, Equatable {
    let id: String
    let etiqueta: String

    static func desde(_ elementos: [ItemCatalogo]) -> [Self] {
        elementos.map { elemento in
            let nombre = elemento.nombre ?? elemento.id
            return Self(id: elemento.id, etiqueta: TextosZona02d.t("voz.texto-2", elemento.modalidad ?? TextosZona02d.t("entrada.sin-modalidad"), nombre))
        }
        .sorted { $0.etiqueta.localizedStandardCompare($1.etiqueta) == .orderedAscending }
    }
}

extension View {
    /// Rotor de una lista reciclada: la fila elegida puede no estar puesta, así que primero se la trae a la vista.
    func rotorDeLista(_ titulo: String, _ entradas: @escaping () -> [EntradaRotorModalidad]) -> some View {
        modifier(RotorDeLista(titulo: titulo, entradas: entradas))
    }
}

private struct RotorDeLista: ViewModifier {
    let titulo: String
    let entradas: () -> [EntradaRotorModalidad]
    @Environment(\.desplazadorFocoFilas) private var desplazador
    @Namespace private var espacio

    func body(content: Content) -> some View {
        content
            .environment(\.espacioRotorLista, espacio)
            .accessibilityRotor(titulo) {
                ForEach(entradas()) { entrada in
                    AccessibilityRotorEntry(Text(entrada.etiqueta), id: entrada.id, in: espacio) { desplazador?.desplazar(entrada.id) }
                }
            }
    }
}

extension EnvironmentValues {
    /// Con qué nombre se apuntan las filas de una lista reciclada en su rotor.
    @Entry var espacioRotorLista: Namespace.ID? = nil
}
