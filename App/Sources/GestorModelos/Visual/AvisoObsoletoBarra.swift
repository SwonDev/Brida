//
//  AvisoObsoletoBarra.swift — aviso de datos desactualizados sin botón propio
//
//  Cuando la barra superior ya ofrece «Actualizar», la franja no repite la acción:
//  describe el estado y remite a ese control. Así hay un único botón de refresco
//  por zona y el componente compartido de estados (`AvisoObsoleto`) no cambia.
//

import GestorModelosCore
import SwiftUI

struct AvisoObsoletoBarra: View {
    let marca: MarcaFrescura

    var body: some View {
        HStack(spacing: Estilo.separacion) {
            IconoPixel(.desactualizado)
                .foregroundStyle(Estilo.estadoTrabajando)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ContratoUX.datosDesactualizados)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                // El botón está en la barra superior: aquí solo va la antigüedad.
                AyudaUnaLineaBrida(marca.frasePendiente())
            }
            Spacer(minLength: 0)
        }
        .margenCaja(Estilo.espacioTarjeta)
        .cajaBrida()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("b4.aviso.obsoleto")
    }
}
