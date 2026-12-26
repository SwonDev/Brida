//
//  VistaAjustes+GeneracionEfimera.swift — preferencia de guardado local.
//

import SwiftUI

struct AjustesGeneracionEfimeraVista: View {
    @Bindable var preferencias: PreferenciasApp

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("generaciones.titulo"),
                   detalle: TextosZona02c.t("generaciones.detalle")) {
            FilaAjusteBrida(TextosZona02c.t("generaciones.al-generar")) {
                SelectorBrida(
                    opciones: [(false, TextosZona02c.t("generaciones.temporal")), (true, TextosZona02c.t("generaciones.guardar-siempre"))],
                    seleccion: $preferencias.guardarSiempreGeneraciones,
                    etiquetaAccesible: TextosZona02c.t("generaciones.guardar-accesible"))
            }
            Text(preferencias.guardarSiempreGeneraciones
                 ? TextosZona02c.t("generaciones.aviso-guardar")
                 : TextosZona02c.t("generaciones.aviso-temporal"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .anclaAjuste("generaciones.panel")
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var generaciones: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "generaciones", titulo: TextosZona02c.t("generaciones.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "generaciones.panel", control: TextosZona02c.t("generaciones.control"),
                    terminos: ["generaciones", "generación", "generacion", "guardar", "temporal",
                               "24 horas", "galería", "galeria"]),
            ])
    }
}
