//
//  SubtiposVozVista.swift — estado, acción y métrica por subtipo de voz
//
//  Los cinco subtipos son independientes: cada uno muestra si el backend lo
//  publica, si su motor está instalado, qué acción ofrece y la métrica propia
//  del último trabajo de ese mismo modo. Lo que no se midió dice «sin dato».
//

import GestorModelosCore
import SwiftUI

struct SubtiposVozVista: View {
    let estados: [EstadoSubtipoVoz]

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("voz.subtipos.subtipos-de-voz"),
                   detalle: TextosZona02d.t("voz.subtipos.cada-subtipo-tiene-su-estado-su")) {
            VStack(alignment: .leading, spacing: 0) {
                // Sin filas no queda una regla suelta encima del panel.
                if ReglasBrida.reglaInicial(filas: estados.count) { ReglaBrida() }
                ForEach(estados) { estado in
                    fila(estado)
                    ReglaBrida()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("voz.subtipos.subtipos-de-voz"))
    }

    private func fila(_ estado: EstadoSubtipoVoz) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Estilo.espacioControl) {
                    Text(estado.subtipo.titulo).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                    InsigniaBrida(estado.disponible ? TextosZona02d.t("voz.subtipos.disponible") : TextosZona02d.t("voz.subtipos.no-disponible"),
                                  tono: estado.disponible ? .activo : .desconocido)
                        .fixedSize()
                }
                if let motivo = estado.motivo {
                    Text(motivo)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Estilo.espacioGrupo)
            VStack(alignment: .trailing, spacing: 2) {
                Text(estado.accion).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1).truncationMode(.tail).tooltipBrida(estado.accion)
                Text(estado.metrica).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).truncationMode(.tail).tooltipBrida(estado.metrica)
            }
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02d.t("voz.subtipos.accion-metrica", "\(estado.subtipo.titulo)", "\(estado.disponible ? "disponible" : TextosZona02e.t("app.subtipos-voz-vista.no-disponible"))", "\(estado.accion)", "\(estado.metrica)"))
    }
}
