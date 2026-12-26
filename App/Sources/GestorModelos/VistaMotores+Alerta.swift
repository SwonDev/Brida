//
//  VistaMotores+Alerta.swift — antes de cambiar de versión, si el motor ya contesta más despacio
//

import GestorModelosCore
import SwiftUI

struct AvisoCacheVista: View {
    let avisos: [AvisoCache]
    @State private var expandido = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.error)
                    .foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                Text(avisos.first?.titular ?? "")
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Estilo.espacioControl)
                Button(expandido ? TextosZona02d.t("motores.ocultar") : TextosZona02d.t("motores.detalle")) { expandido.toggle() }
                    .accessibilityIdentifier("b4.motores.alerta.detalle")
                    .accessibilityLabel(expandido ? TextosZona02d.t("motores.ocultar-detalle-accesible")
                                                  : TextosZona02d.t("motores.ver-detalle-accesible"))
                    .buttonStyle(.bridaSecundario)
            }
            if expandido {
                ReglaBrida()
                ForEach(avisos) { aviso in
                    Text(aviso.resumen).font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cajaBrida(borde: Estilo.estadoTrabajando.opacity(0.6))
        .accessibilityElement(children: .contain)
    }
}
