//
//  AjustesSpotlightVista.swift — privacidad del índice de chats
//

import SwiftUI

struct AjustesSpotlightVista: View {
    @Environment(PreferenciasApp.self) private var preferencias

    var body: some View {
        PanelBrida(titulo: TextosZona02a.t("zona02a.ajustesspotlightvistaswift.005"),
                   detalle: TextosZona02a.t("zona02a.ajustesspotlightvistaswift.001")) {
            InterruptorBrida(
                TextosZona02a.t("zona02a.ajustesspotlightvistaswift.002"),
                activo: Binding(
                    get: { preferencias.indexarChatsSpotlight },
                    set: { nuevo in
                        preferencias.indexarChatsSpotlight = nuevo
                        IndexadorSpotlightBrida.compartido.aplicarPreferenciaChats(nuevo)
                    })
            )
            .anclaAjuste("spotlight.interruptor")
            Text(preferencias.indexarChatsSpotlight
                 ? TextosZona02a.t("zona02a.ajustesspotlightvistaswift.003")
                 : TextosZona02a.t("zona02a.ajustesspotlightvistaswift.004"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .id("spotlight.panel")
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var spotlight: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "spotlight", titulo: TextosZona02a.t("zona02a.ajustesspotlightvistaswift.006"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "spotlight.interruptor", control: TextosZona02a.t("zona02a.ajustesspotlightvistaswift.002"),
                    terminos: ["spotlight", "búsqueda", "busqueda", "macos", "indexar", "índice", "indice",
                               "conversaciones", "chats", "privacidad", "título", "titulo"],
                    ancla: "spotlight.panel"),
            ])
    }
}
