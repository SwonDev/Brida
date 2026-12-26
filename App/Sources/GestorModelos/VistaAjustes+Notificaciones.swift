//
//  VistaAjustes+Notificaciones.swift — avisos locales
//
//  El permiso del sistema se pide solo al activar el interruptor general, nunca
//  al arrancar ni al entrar en Ajustes. Cada tipo se puede apagar por separado;
//  apagar un tipo no borra lo ya publicado. Si el permiso se deniega, el
//  interruptor vuelve a su estado y se explica el motivo sin insistir.
//

import GestorModelosCore
import SwiftUI

struct AjustesNotificacionesVista: View {
    @Environment(PreferenciasApp.self) private var preferencias
    @State private var motivo = ""

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("notificaciones.titulo"),
                   detalle: TextosZona02c.t("notificaciones.detalle")) {
            InterruptorBrida(
                TextosZona02c.t("notificaciones.avisos-brida"),
                activo: Binding(
                    get: { preferencias.avisosActivados },
                    set: { cambiar($0) }
                )
            )
            .anclaAjuste("avisos.interruptor")
            Text(TextosZona02c.t("notificaciones.sin-datos"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if preferencias.avisosActivados {
                ReglaBrida()
                EtiquetaBrida(TextosZona02c.t("notificaciones.avisar-de"))
                ForEach(TipoAvisoBrida.disponibles, id: \.rawValue) { tipo in
                    InterruptorBrida(
                        tipo.etiqueta,
                        activo: Binding(
                            get: { preferencias.avisosActivos(para: tipo) },
                            set: { preferencias.fijarAvisos($0, para: tipo) }
                        )
                    )
                    .tooltipBrida(tipo.detalle)
                    .anclaAjuste("avisos.tipo.\(tipo.rawValue)")
                }
            }
            if !motivo.isEmpty {
                Text(motivo)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosZona02c.t("notificaciones.permiso-accesible", motivo))
            }
        }
        .id("avisos.panel")
    }

    private func cambiar(_ activar: Bool) {
        guard activar != preferencias.avisosActivados else { return }
        motivo = ""
        guard activar else {
            preferencias.avisosActivados = false
            NotificacionesBrida.compartidas.desactivar()
            return
        }
        Task {
            let concedido = await NotificacionesBrida.compartidas.pedirPermiso()
            await MainActor.run {
                if concedido {
                    preferencias.avisosActivados = true
                } else {
                    preferencias.avisosActivados = false
                    motivo = TextosZona02c.t("notificaciones.permiso-denegado")
                }
            }
        }
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    /// El interruptor general siempre existe; los tipos solo cuando el panel
    /// los dibuja. El índice anuncia únicamente controles presentes.
    static func avisos(activos: Bool) -> FichaIndiceAjustes {
        var entradas = [
            EntradaIndiceAjustes(
                id: "avisos.interruptor", control: TextosZona02c.t("notificaciones.avisos-brida"),
                terminos: ["notificaciones", "notificación", "notificacion", "avisos", "aviso",
                           "permiso", "macos", "sistema"],
                ancla: "avisos.panel"),
        ]
        if activos {
            entradas += TipoAvisoBrida.disponibles.map { tipo in
                EntradaIndiceAjustes(
                    id: "avisos.tipo.\(tipo.rawValue)",
                    control: tipo.etiqueta,
                    terminos: [tipo.rawValue, tipo.detalle],
                    ancla: "avisos.panel")
            }
        }
        return FichaIndiceAjustes(id: "avisos", titulo: TextosZona02c.t("notificaciones.titulo"), entradas: entradas)
    }
}
