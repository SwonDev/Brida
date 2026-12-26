//
//  TarjetasInicio.swift — piezas visuales de la pantalla Inicio
//
//  Sin colores ni tipografías propias: todo sale de Estilo.swift y de los
//  estilos semánticos del sistema. Cada cifra muestra su procedencia.
//

import GestorModelosCore
import SwiftUI

/// Aviso exacto: sin reparación ofrecida mientras haya slots activos.
struct AvisoPrefill: View {
    let texto: String
    let marca: MarcaFrescura

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(texto, icono: .aviso)
                .font(Estilo.mono(13))
                .foregroundStyle(Estilo.estadoTrabajando)
            Text(TextosZona02c.t("inicio.huecos-sin-salud"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            Text(marca.resumen()).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Estilo.espacioTarjeta)
        .cajaBrida(borde: Estilo.estadoTrabajando.opacity(0.55))
        .accessibilityElement(children: .combine)
    }
}
