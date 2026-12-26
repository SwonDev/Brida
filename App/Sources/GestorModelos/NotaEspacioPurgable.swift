//  NotaEspacioPurgable.swift — por qué el Finder dice que hay más sitio

import GestorModelosCore
import SwiftUI

/// El Finder suma a lo libre lo que macOS todavía ocupa y podría soltar. Brida cuenta solo lo libre, y aquí dice la diferencia.
struct NotaEspacioPurgable: View {
    /// Una ruta del disco; fuera del interno no hay nada que aclarar.
    let ruta: String
    @State private var bytes: Int64 = 0

    var body: some View {
        // Sin texto no hay vista a la que colgarle la tarea: el hueco vacío la sostiene.
        ZStack {
            if let aviso = Self.texto(bytes) {
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: ruta) { bytes = await Task.detached { [ruta] in EspacioDisco.purgable(en: ruta) }.value }
    }

    static func texto(_ bytes: Int64) -> String? {
        bytes >= 1_000_000_000 ? TextosZona02c.t("almacenamiento.purgable", FormatoNumeros.bytes(bytes)) : nil
    }
}
