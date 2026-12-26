//
//  AjustesSonidosVista.swift — interruptor de sonidos de interfaz
//

import GestorModelosCore
import SwiftUI

struct AjustesSonidosVista: View {
    @Environment(PreferenciasApp.self) private var preferencias

    var body: some View {
        PanelBrida(titulo: TextosZona02a.t("sonidos.titulo"),
                   detalle: TextosZona02a.t("sonidos.detalle")) {
            InterruptorBrida(
                TextosZona02a.t("sonidos.titulo"),
                activo: Binding(get: { preferencias.sonidosInterfaz },
                                set: { preferencias.sonidosInterfaz = $0 })
            )
            .anclaAjuste("sonidos.interruptor")
            Text(TextosZona02a.t("sonidos.aviso-macos"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Text(TextosZona02a.t("sonidos.descripcion"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var sonidos: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "sonidos", titulo: TextosZona02a.t("sonidos.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "sonidos.interruptor", control: TextosZona02a.t("sonidos.titulo"),
                    terminos: ["sonidos", "sonido", "audio", "efectos", "interfaz"]),
            ])
    }
}
