//
//  AvisoEnvioVista.swift — «Enviado a…» con deshacer
//
//  Un solo aviso a la vez, opaco y con borde de 1 pt. No tapa la acción
//  principal: aparece abajo a la derecha y se retira solo. «Deshacer» ejecuta
//  la vuelta atrás que registró el destino, no una recarga de la sección.
//

import SwiftUI

struct AvisoEnvioVista: View {
    @State private var registro = RegistroEnviosA.compartido
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        ZStack { contenido }
            .animation(MovimientoBrida.fundido(registro.aviso == nil ? .salida : .estandar, reducir: reducir),
                       value: registro.aviso?.texto)
    }

    @ViewBuilder
    private var contenido: some View {
        if let aviso = registro.aviso {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(aviso.esError ? .error : .aplicado)
                    .foregroundStyle(aviso.esError ? Estilo.estadoError : Estilo.estadoActivo)
                    .accessibilityHidden(true)
                Text(aviso.texto)
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.texto)
                    .lineLimit(aviso.esError ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                if aviso.deshacer != nil {
                    Button(TextosZona02a.t("aviso.deshacer")) { registro.ejecutarDeshacer() }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("aviso.deshacer.accesible"))
                }
                Button { registro.cerrar() } label: {
                    IconoPixel(.cerrar)
                        .foregroundStyle(Estilo.textoSecundario)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(EstiloBotonPlanoBrida())
                .accessibilityLabel(TextosZona02a.t("aviso.cerrar.accesible"))
            }
            .padding(.horizontal, Estilo.espacioControl)
            .padding(.vertical, Estilo.espacioMicro)
            .cajaBrida()
            .transition(.aviso(reducir: reducir))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(aviso.esError ? TextosZona02a.t("aviso.accesible.error", aviso.texto) : TextosZona02a.t("aviso.accesible.envio", aviso.texto))
        }
    }
}
