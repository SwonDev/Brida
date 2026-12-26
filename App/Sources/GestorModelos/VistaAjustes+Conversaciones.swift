//
//  VistaAjustes+Conversaciones.swift — Ajustes: con qué empieza una conversación nueva del Asistente
//

import GestorModelosCore
import SwiftUI

struct ConversacionesNuevasAjustesVista: View {
    @Bindable var preferencias: PreferenciasApp

    var body: some View {
        PanelBrida(titulo: TextosZona02a.t("ajustes.chat.titulo"), detalle: TextosZona02a.t("ajustes.chat.detalle")) {
            SelectorBrida(opciones: HarnessChat.modos.map { ($0 != nil, HarnessChat.titulo($0)) },
                          seleccion: $preferencias.chatConHerramientas, etiquetaAccesible: TextosZona02a.t("ajustes.chat.titulo"))
                .anclaAjuste("conversaciones.selector")
        }
        .anclaAjuste("conversaciones.panel")
    }
}

extension FichaIndiceAjustes {
    static var conversacionesNuevas: FichaIndiceAjustes {
        FichaIndiceAjustes(id: "conversaciones", titulo: TextosZona02a.t("ajustes.chat.titulo"), entradas: [
            EntradaIndiceAjustes(id: "conversaciones.selector", control: HarnessChat.titulo(.omp),
                                 terminos: ["asistente", "chat", "herramientas", "conversar", "OMP", "assistant", "tools", "助手", "工具"],
                                 ancla: "conversaciones.panel"),
        ])
    }
}
